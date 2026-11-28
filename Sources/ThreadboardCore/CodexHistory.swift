import Foundation
import CSQLite

private final class ReadOnlySQLite {
    private let db: OpaquePointer

    init?(_ url: URL) {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        db = handle
        sqlite3_busy_timeout(db, 100)
    }

    deinit { sqlite3_close(db) }

    func rows(_ query: String, _ visit: (OpaquePointer) -> Void) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            visit(statement)
            status = sqlite3_step(statement)
        }
        return status == SQLITE_DONE
    }

    func columns(in table: String) -> Set<String> {
        var result: Set<String> = []
        _ = rows("PRAGMA table_info(\(table))") { row in
            if let name = text(row, 1) { result.insert(name) }
        }
        return result
    }
}

private func text(_ row: OpaquePointer, _ column: Int32) -> String? {
    guard let bytes = sqlite3_column_text(row, column) else { return nil }
    return String(cString: bytes)
}

private func database(in files: [URL], prefix: String) -> URL? {
    files.compactMap { url -> (Int, URL)? in
        let name = url.deletingPathExtension().lastPathComponent
        guard url.pathExtension == "sqlite", name.hasPrefix(prefix),
              let version = Int(name.dropFirst(prefix.count)), FileStamp(url) != nil else { return nil }
        return (version, url)
    }.max(by: { $0.0 < $1.0 })?.1
}

struct CodexEntry {
    let title: String?
    let cwd: String?
    let date: Date
    let archived: Bool
    let visible: Bool
    let hasPrompt: Bool
    let context: SessionContext
}

struct CodexHistory {
    let entries: [UUID: CodexEntry]
    let signals: [UUID: TurnSignal]
    private let history: ReadOnlySQLite?

    init(files: [URL]) {
        if let url = database(in: files, prefix: "state_"), let db = ReadOnlySQLite(url) {
            entries = Self.readEntries(db)
        } else {
            entries = [:]
        }

        if let url = database(in: files, prefix: "thread_history_"), let db = ReadOnlySQLite(url) {
            history = db
            signals = Self.readSignals(db)
        } else {
            history = nil
            signals = [:]
        }
    }

    func messages(for ids: Set<UUID>, query: ChatSearch, chats: [Chat]) -> [String: Int] {
        guard let history, !ids.isEmpty else { return [:] }
        let chatsByID = Dictionary(uniqueKeysWithValues: chats.map { ($0.id, $0) })
        var missing = chatsByID.mapValues { query.missingTerms(in: $0) }
        var found: [String: Set<String>] = [:]
        var result: [String: Int] = [:]
        let sortedIDs = ids.sorted(by: { $0.uuidString < $1.uuidString })
        // SQLite text UUIDs are built only from validated UUID values. Omit tool data and internal reasoning.
        for batch in stride(from: 0, to: ids.count, by: 200) {
            if Task.isCancelled { break }
            let parameters = sortedIDs[batch..<min(batch + 200, ids.count)]
                .map { "'\($0.uuidString.lowercased())'" }.joined(separator: ",")
            _ = history.rows("""
                SELECT thread_id, item_json FROM thread_items
                WHERE thread_id IN (\(parameters)) AND item_type IN ('userMessage', 'agentMessage')
                  AND length(item_json) <= 524288
                ORDER BY thread_id, rollout_ordinal
                """) { row in
                guard !Task.isCancelled, let threadID = text(row, 0) else { return }
                let id = "codex:\(threadID.lowercased())"
                guard var terms = missing[id], !terms.isEmpty,
                      let json = text(row, 1), let item = object(Data(json.utf8)) else { return }
                let message: String
                if item["type"] as? String == "userMessage" {
                    message = userText(visibleText(item["content"], types: ["text", "input_text"]))
                } else {
                    message = nonempty(item["text"]) ?? ""
                }
                let normalized = ChatSearch.normalize(message.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                let matched = terms.filter { normalized.contains($0) }
                guard !matched.isEmpty else { return }
                terms.subtract(matched)
                missing[id] = terms
                found[id, default: []].formUnion(matched)
                if terms.isEmpty, let chat = chatsByID[id] {
                    result[id] = query.score(for: chat, additionalText: found[id, default: []].joined(separator: "\n"))
                }
            }
        }
        return result
    }

    private static func readEntries(_ db: ReadOnlySQLite) -> [UUID: CodexEntry] {
        let columns = db.columns(in: "threads")
        guard columns.contains("id") else { return [:] }
        func col(_ name: String) -> String { columns.contains(name) ? name : "NULL" }
        let title = ["name", "title", "preview", "first_user_message"].map { "nullif(\(col($0)), '')" }.joined(separator: ",")
        var result: [UUID: CodexEntry] = [:]
        let ok = db.rows("""
            SELECT id, coalesce(\(title)), \(col("cwd")), coalesce(\(col("updated_at_ms")), \(col("updated_at"))),
                \(col("archived")), \(col("source")), \(col("has_user_event")), \(col("attached_thread_parent_id")),
                \(col("originator"))
            FROM threads
            """) { row in
            guard let id = text(row, 0).flatMap(UUID.init(uuidString:)) else { return }
            let source = text(row, 5)?.lowercased() ?? ""
            let notChild = !source.contains("subagent") && text(row, 7) == nil
            let title = text(row, 1)
            result[id] = CodexEntry(
                title: title, cwd: text(row, 2),
                date: timestamp(sqlite3_column_int64(row, 3)) ?? .distantPast,
                archived: sqlite3_column_int(row, 4) != 0, visible: notChild,
                hasPrompt: title != nil || sqlite3_column_int(row, 6) != 0,
                context: .codex(source: source, originator: text(row, 8))
            )
        }
        return ok ? result : [:]
    }

    private static func readSignals(_ db: ReadOnlySQLite) -> [UUID: TurnSignal] {
        let columns = db.columns(in: "thread_turns")
        guard ["thread_id", "turn_id", "status", "rollout_ordinal"].allSatisfy(columns.contains) else { return [:] }
        let start = columns.contains("started_at") ? "started_at" : "NULL"
        let end = columns.contains("completed_at") ? "completed_at" : "NULL"
        let turnID = columns.contains("root_turn_id") ? "coalesce(root_turn_id, turn_id)" : "turn_id"
        var result: [UUID: TurnSignal] = [:]
        let ok = db.rows("""
            SELECT thread_id, turn_id, status, event_date FROM (
                SELECT thread_id, \(turnID) AS turn_id, status, coalesce(\(end), \(start)) AS event_date,
                    row_number() OVER (PARTITION BY thread_id ORDER BY rollout_ordinal DESC) AS rank
                FROM thread_turns
            ) WHERE rank = 1
            """) { row in
            guard let id = text(row, 0).flatMap(UUID.init(uuidString:)), let turn = text(row, 1) else { return }
            let activity: Activity
            switch text(row, 2) {
            case "completed": activity = .finished
            case "inProgress": activity = .running
            case "interrupted": activity = .interrupted
            case "failed": activity = .checkSession
            default: return
            }
            result[id] = TurnSignal(
                activity: activity, turn: turn, date: timestamp(sqlite3_column_int64(row, 3)) ?? .distantPast
            )
        }
        return ok ? result : [:]
    }
}
