import argparse
import datetime
import json
import os
from pathlib import Path
import sqlite3
import sys
import time
import uuid


def session_id(value):
    try:
        return str(uuid.UUID(str(value)))
    except (ValueError, TypeError, AttributeError):
        return None


def timestamp(value):
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return value / 1000 if value > 100_000_000_000 else max(0, value)
    if isinstance(value, str):
        try:
            return datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
        except ValueError:
            pass
    return 0


class Cursor:
    def __init__(self):
        self.identity = None
        self.offset = 0
        self.pending = b""
        self.discarding = False

    def read(self, path, consume, bounded=False):
        stat = path.stat()
        identity = (stat.st_ino, stat.st_size, stat.st_mtime_ns)
        if self.identity == identity:
            return
        if self.identity and (self.identity[0] != stat.st_ino or stat.st_size < self.offset
                              or self.identity[1] == stat.st_size):
            self.__init__()
            consume(None)
        with path.open("rb") as stream:
            ranges = [(self.offset, stat.st_size)]
            if bounded and self.identity is None and stat.st_size > 736 * 1024:
                ranges = [(0, 96 * 1024), (stat.st_size - 640 * 1024, stat.st_size)]
            for index, (start, end) in enumerate(ranges):
                if index:
                    self.pending = b""
                    self.discarding = True
                stream.seek(start)
                self.offset = start
                while self.offset < end:
                    chunk = stream.read(min(64 * 1024, end - self.offset))
                    if not chunk:
                        break
                    self.offset += len(chunk)
                    pieces = chunk.split(b"\n")
                    for piece in pieces[:-1]:
                        if not self.discarding and len(self.pending) + len(piece) <= 512 * 1024:
                            try:
                                row = json.loads(self.pending + piece)
                                if isinstance(row, dict):
                                    consume(row)
                            except (ValueError, UnicodeError):
                                pass
                        self.pending = b""
                        self.discarding = False
                    tail = pieces[-1]
                    if len(self.pending) + len(tail) > 512 * 1024:
                        self.pending = b""
                        self.discarding = True
                    elif not self.discarding:
                        self.pending += tail
        self.identity = identity


class Transcript:
    def __init__(self):
        self.cursor = Cursor()
        self.reset()

    def reset(self):
        self.activity = "ready"
        self.turn = ""
        self.date = 0
        self.activity_at = 0
        self.cwd = None
        self.prompt = False
        self.excluded = False

    def consume(self, row):
        if row is None:
            self.reset()
            return
        payload = row.get("payload")
        if not isinstance(payload, dict):
            return
        envelope = row.get("type")
        kind = payload.get("type")
        date = timestamp(row.get("timestamp"))
        turn = payload.get("root_turn_id") or payload.get("turn_id") or row.get("id") or str(date)
        if envelope == "session_meta":
            self.cwd = payload.get("cwd") or self.cwd
            self.excluded = "subagent" in str(payload.get("source", "")).lower()
            return
        if envelope == "event_msg":
            if kind not in {"task_started", "turn_started", "task_complete", "turn_complete", "turn_completed",
                            "task_aborted", "turn_aborted", "turn_interrupted", "task_failed", "turn_failed",
                            "user_message", "agent_message"}:
                return
            self.activity_at = max(self.activity_at, date)
            if kind in {"task_started", "turn_started"}:
                self.set("running", turn, date)
            elif kind in {"task_complete", "turn_complete", "turn_completed"}:
                if date < self.date and self.turn != turn:
                    return
                failed = payload.get("error") is not None or ("last_agent_message" in payload and payload["last_agent_message"] is None)
                self.set("checkSession" if failed else "finished", turn, date)
            elif kind in {"task_aborted", "turn_aborted", "turn_interrupted"}:
                if date >= self.date or self.turn == turn:
                    self.set("interrupted", turn, date)
            elif kind in {"task_failed", "turn_failed"}:
                self.set("checkSession", turn, date)
            elif kind == "user_message" and payload.get("message"):
                self.prompt = True
                if self.activity != "running" and date > self.date:
                    self.set("running", turn, date)
        elif envelope == "response_item" and kind == "message":
            self.activity_at = max(self.activity_at, date)
            if payload.get("role") == "user":
                self.prompt = True
                if self.activity != "running" and date > self.date:
                    self.set("running", turn, date)

    def set(self, activity, turn, date):
        self.activity = activity
        self.turn = str(turn or self.turn)
        self.date = max(self.date, date)


class Database:
    def __init__(self):
        self.path = None
        self.inode = None
        self.connection = None
        self.version = None
        self.cache = []

    def read(self, home, prefix, query):
        candidates = []
        for path in home.glob(prefix + "*.sqlite"):
            try:
                candidates.append((int(path.stem[len(prefix):]), path))
            except ValueError:
                pass
        if not candidates:
            return []
        path = max(candidates)[1]
        inode = path.stat().st_ino
        if self.path != path or self.inode != inode:
            if self.connection:
                self.connection.close()
            self.connection = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True, timeout=0.1, isolation_level=None)
            self.connection.row_factory = sqlite3.Row
            self.connection.execute("PRAGMA query_only=ON")
            self.path, self.inode, self.version = path, inode, None
        version = self.connection.execute("PRAGMA data_version").fetchone()[0]
        if version != self.version:
            self.cache = [dict(row) for row in self.connection.execute(query(self.connection))]
            self.version = version
        return self.cache


class Reader:
    def __init__(self, home):
        self.home = home
        self.state = Database()
        self.history = Database()
        self.index = Cursor()
        self.titles = {}
        self.transcripts = {}

    def title(self, row):
        if row is None:
            self.titles.clear()
        elif session_id(row.get("id")) and isinstance(row.get("thread_name"), str):
            self.titles[session_id(row["id"])] = row["thread_name"]

    def read(self):
        partial = False
        entries, signals = {}, {}
        try:
            def state_query(connection):
                columns = {row[1] for row in connection.execute("PRAGMA table_info(threads)")}
                names = [name for name in ["id", "name", "title", "preview", "cwd", "source", "originator", "archived",
                         "updated_at", "updated_at_ms", "recency_at", "recency_at_ms", "attached_thread_parent_id", "has_user_event"] if name in columns]
                return "SELECT " + ",".join(names) + " FROM threads"
            entries = {session_id(row["id"]): row for row in self.state.read(self.home, "state_", state_query) if session_id(row.get("id"))}
        except (OSError, sqlite3.Error):
            partial = True
        try:
            def history_query(connection):
                columns = {row[1] for row in connection.execute("PRAGMA table_info(thread_turns)")}
                turn = "coalesce(root_turn_id,turn_id)" if "root_turn_id" in columns else "turn_id"
                return ("SELECT thread_id,turn_id,status,event_date FROM (SELECT thread_id," + turn
                        + " AS turn_id,status,coalesce(completed_at,started_at) AS event_date,"
                        + "row_number() OVER (PARTITION BY thread_id ORDER BY rollout_ordinal DESC) AS rank FROM thread_turns) WHERE rank=1")
            signals = {session_id(row["thread_id"]): row for row in self.history.read(self.home, "thread_history_", history_query)}
        except (OSError, sqlite3.Error):
            partial = True
        try:
            path = self.home / "session_index.jsonl"
            if path.exists():
                self.index.read(path, self.title)
        except OSError:
            partial = True
        logs = {}
        try:
            for folder, archived in [("sessions", False), ("archived_sessions", True)]:
                for path in (self.home / folder).glob("**/rollout-*.jsonl"):
                    identity = session_id(path.stem[-36:])
                    if identity and not path.is_symlink():
                        logs.setdefault(identity, (path, archived))
        except OSError:
            partial = True
        chats = []
        visited = set()
        now = time.time()
        for identity in sorted(set(entries) | set(logs)):
            entry = entries.get(identity, {})
            if entry.get("attached_thread_parent_id") or "subagent" in str(entry.get("source", "")).lower():
                continue
            log = logs.get(identity)
            parsed = None
            modified = 0
            if log:
                path = log[0]
                visited.add(path)
                parsed = self.transcripts.setdefault(path, Transcript())
                try:
                    modified = path.stat().st_mtime
                    parsed.cursor.read(path, parsed.consume, bounded=True)
                except OSError:
                    partial = True
            if parsed and parsed.excluded:
                continue
            has_title = any(str(entry.get(key) or "").strip() for key in ["name", "title", "preview"])
            if not (has_title or entry.get("has_user_event") or (parsed and parsed.prompt) or identity in signals or identity in self.titles):
                continue
            activity = parsed.activity if parsed else "ready"
            turn = parsed.turn if parsed else ""
            date = parsed.date if parsed else 0
            activity_at = parsed.activity_at if parsed else 0
            indexed = signals.get(identity)
            if indexed:
                indexed_date = timestamp(indexed.get("event_date"))
                state = {"completed": "finished", "inProgress": "running", "interrupted": "interrupted", "failed": "checkSession"}.get(indexed["status"])
                if state and (activity == "ready" or indexed_date > date or (indexed["turn_id"] == turn and activity == "running" and state != "running")):
                    activity, turn, date = state, indexed["turn_id"], indexed_date
            revision = str(turn) + ":" + activity
            if activity == "running" and now - max(date, activity_at, modified) > 3600:
                activity = "checkSession"
            title = self.titles.get(identity) or entry.get("name") or entry.get("title") or entry.get("preview") or "Untitled Codex chat"
            updated = max(date, activity_at, *(timestamp(entry.get(key)) for key in ["updated_at_ms", "updated_at", "recency_at_ms", "recency_at"]))
            chats.append({"id": identity, "title": " ".join(str(title).split())[:160], "cwd": (parsed.cwd if parsed else None) or entry.get("cwd"),
                          "updatedAt": updated, "activity": activity, "revision": revision, "archived": bool(entry.get("archived")) or bool(log and log[1])})
        self.transcripts = {path: value for path, value in self.transcripts.items() if path in visited}
        return {"version": 1, "partial": partial, "chats": chats}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--watch", action="store_true")
    parser.add_argument("--codex-home", type=Path, default=Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex"))))
    options = parser.parse_args()
    reader = Reader(options.codex_home)
    while True:
        try:
            print(json.dumps(reader.read(), separators=(",", ":")), flush=True)
        except BrokenPipeError:
            return
        except (OSError, sqlite3.Error):
            print(json.dumps({"version": 1, "partial": True, "chats": []}), flush=True)
        if not options.watch:
            return
        time.sleep(4)


if __name__ == "__main__":
    main()
