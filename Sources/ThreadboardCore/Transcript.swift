import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

typealias Record = [String: Any]

func object(_ data: Data) -> Record? {
    (try? JSONSerialization.jsonObject(with: data)) as? Record
}

func object(at url: URL, limit: Int = 2 * 1024 * 1024) -> Record? {
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    guard let bytes = try? file.read(upToCount: limit + 1), bytes.count <= limit else { return nil }
    return object(bytes)
}

func displayTitle(_ candidates: String?...) -> String {
    for candidate in candidates {
        guard let candidate else { continue }
        let title = candidate.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !title.isEmpty { return String(title.prefix(160)) }
    }
    return "Untitled chat"
}

func nonempty(_ value: Any?) -> String? {
    guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return text
}

func timestamp(_ value: Any?) -> Date? {
    if let number = value as? NSNumber {
        let seconds = number.doubleValue
        guard seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1000 : seconds)
    }
    guard let string = value as? String else { return nil }
    return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string))
        ?? (try? Date.ISO8601FormatStyle().parse(string))
}

struct FileStamp: Equatable {
    let size: UInt64
    let inode: UInt64
    let modified: Date

    init?(_ url: URL) {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            path.map { lstat($0, &info) == 0 } ?? false
        }), info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return nil }
        size = UInt64(info.st_size)
        inode = UInt64(info.st_ino)
        #if canImport(Darwin)
        let modified = info.st_mtimespec
        #else
        let modified = info.st_mtim
        #endif
        self.modified = Date(timeIntervalSince1970: Double(modified.tv_sec) + Double(modified.tv_nsec) / 1_000_000_000)
    }
}

// Keep incomplete writes until the next refresh. Skip oversized records without loading them into memory.
struct LineCursor {
    private(set) var stamp: FileStamp?
    private var offset: UInt64 = 0
    private var pending = Data()
    private var discarding = false
    private static let maxLineBytes = 512 * 1024

    mutating func read(_ url: URL, stamp current: FileStamp, limitInitialScan: Bool = false, line: (Data) -> Void) throws {
        guard stamp != current || offset < current.size else { return }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let head: UInt64 = 96 * 1024
        let tail: UInt64 = 640 * 1024
        if stamp == nil, offset == 0, limitInitialScan, current.size > head + tail {
            try consume(file, through: head, line: line)
            // The middle isn't needed to recover the first prompt or the latest turn. Resume at a line boundary.
            pending.removeAll()
            discarding = true
            offset = current.size - tail
        }
        try consume(file, through: current.size, line: line)
        stamp = current
    }

    private mutating func consume(_ file: FileHandle, through end: UInt64, line: (Data) -> Void) throws {
        try file.seek(toOffset: offset)
        while offset < end {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: Int(min(64 * 1024, end - offset))),
                  !chunk.isEmpty else { break }
            offset += UInt64(chunk.count)
            var start = chunk.startIndex
            while start < chunk.endIndex, let newline = chunk[start...].firstIndex(of: 10) {
                append(chunk[start..<newline])
                if !discarding, !pending.isEmpty { line(pending) }
                pending.removeAll(keepingCapacity: true)
                discarding = false
                start = newline + 1
            }
            append(chunk[start...])
        }
    }

    func shouldReset(for current: FileStamp) -> Bool {
        guard let stamp else { return false }
        return stamp.inode != current.inode || current.size < offset
            || (stamp.size == current.size && stamp.modified != current.modified)
    }

    private mutating func append(_ bytes: Data.SubSequence) {
        guard !discarding else { return }
        if pending.count + bytes.count > Self.maxLineBytes {
            pending.removeAll()
            discarding = true
        } else {
            pending.append(contentsOf: bytes)
        }
    }
}

struct MessageBuffer {
    private var first = ""
    private var recent = [String]()
    private var recentBytes = 0

    mutating func add(_ text: String) {
        guard !text.isEmpty else { return }
        let normalized = ChatSearch.normalize(String(text.prefix(24_000)).split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard !normalized.isEmpty, recent.last != normalized, first != normalized else { return }
        if first.isEmpty {
            first = normalized
            return
        }
        let bytes = normalized.utf8.count
        recent.append(normalized)
        recentBytes += bytes
        // Preserve the original prompt and a bounded amount of the latest conversation.
        if recentBytes > 96 * 1024 {
            var count = 0
            while recentBytes > 72 * 1024, count < recent.count - 1 {
                recentBytes -= recent[count].utf8.count
                count += 1
            }
            recent.removeFirst(count)
        }
    }

    var searchable: String { ([first] + recent).joined(separator: "\n") }
}

struct TurnSignal {
    var activity: Activity = .ready
    var turn = ""
    var date = Date.distantPast

    var revision: String { "\(turn):\(activity.rawValue)" }

    mutating func set(_ activity: Activity, turn: String?, date: Date) {
        self.activity = activity
        if let turn, !turn.isEmpty { self.turn = turn }
        self.date = max(self.date, date)
    }
}

struct Transcript {
    var cursor = LineCursor()
    var firstPrompt: String?
    var title: String?
    var cwd: String?
    var excluded = false
    var signal = TurnSignal()
    var activityAt = Date.distantPast
    var hasProviderTurn = false
    var continuedIn: UUID?
    var context: SessionContext?
    private var messages = MessageBuffer()
    private(set) var searchText = ""

    var lastActivity: Date { max(activityAt, signal.date) }

    mutating func update(_ file: URL, stamp: FileStamp, source: ChatSource) throws {
        if cursor.shouldReset(for: stamp) { self = Transcript() }
        guard cursor.stamp != stamp else { return }
        var reader = cursor
        try reader.read(file, stamp: stamp, limitInitialScan: true) { line in
            // Fast path for large tool outputs and repeated telemetry, before JSON decoding.
            guard !Self.shouldSkip(line, source: source), let record = object(line) else { return }
            if source == .codex { consumeCodex(record, fallbackDate: stamp.modified) }
            else { consumeClaude(record, fallbackDate: stamp.modified) }
        }
        cursor = reader
        searchText = messages.searchable
    }

    static func shouldSkip(_ line: Data, source: ChatSource) -> Bool {
        // Only skip based on the envelope's leading type, never on text inside a prompt or tool result.
        let prefix = line.prefix(250)
        if source == .codex {
            guard prefix.starts(with: codexPrefix),
                  let timestampEnd = prefix[codexPrefix.count...].firstIndex(of: 34) else { return false }
            var position = timestampEnd + 1
            if prefix[position...].starts(with: ordinalKey) {
                position += ordinalKey.count
                guard let ordinalEnd = prefix[position...].firstIndex(of: 44),
                      prefix[position..<ordinalEnd].allSatisfy({ (48...57).contains($0) }) else { return false }
                position = ordinalEnd
            }
            guard prefix[position...].starts(with: typeKey) else { return false }
            let start = position + typeKey.count
            guard let end = prefix[start...].firstIndex(of: 34) else { return false }
            let kind = String(decoding: prefix[start..<end], as: UTF8.self)
            if kind == "session_meta" { return false }
            if kind != "event_msg" && kind != "response_item" { return true }
            let payload = end + 1
            guard prefix[payload...].starts(with: payloadKey) else { return false }
            let payloadStart = payload + payloadKey.count
            guard let payloadEnd = prefix[payloadStart...].firstIndex(of: 34) else { return false }
            let type = String(decoding: prefix[payloadStart..<payloadEnd], as: UTF8.self)
            return kind == "event_msg" ? !codexEvents.contains(type) : type != "message"
        }
        guard prefix.starts(with: claudePrefix),
              let end = prefix[claudePrefix.count...].firstIndex(of: 34) else { return false }
        return !claudeEvents.contains(String(decoding: prefix[claudePrefix.count..<end], as: UTF8.self))
    }

    private static let codexPrefix = Data("{\"timestamp\":\"".utf8)
    private static let claudePrefix = Data("{\"type\":\"".utf8)
    private static let ordinalKey = Data(",\"ordinal\":".utf8)
    private static let typeKey = Data(",\"type\":\"".utf8)
    private static let payloadKey = Data(",\"payload\":{\"type\":\"".utf8)
    private static let codexEvents: Set<String> = [
        "task_started", "turn_started", "task_complete", "turn_complete", "turn_completed", "turn_aborted",
        "task_aborted", "turn_interrupted", "turn_failed", "task_failed", "user_message", "agent_message",
    ]
    private static let claudeEvents: Set<String> = ["user", "assistant", "system", "custom-title", "ai-title", "summary", "continued-in"]

    private mutating func consumeCodex(_ row: Record, fallbackDate: Date) {
        guard let type = row["type"] as? String, let payload = row["payload"] as? Record else { return }
        let date = timestamp(row["timestamp"]) ?? fallbackDate
        let kind = payload["type"] as? String
        let turn = nonempty(payload["root_turn_id"]) ?? nonempty(payload["turn_id"])
        switch type {
        case "session_meta":
            cwd = nonempty(payload["cwd"]) ?? cwd
            let source = payload["source"]
            context = SessionContext.codex(source: source, originator: nonempty(payload["originator"]), metadata: payload)
            if (source as? String)?.lowercased().hasPrefix("subagent") == true
                || (source as? Record)?["subagent"] != nil {
                excluded = true
            }
        case "event_msg":
            switch kind {
            case "task_started", "turn_started":
                hasProviderTurn = true
                signal.set(.running, turn: turn ?? turnKey(row, date), date: date)
            case "task_complete", "turn_complete", "turn_completed":
                if let turn, !signal.turn.isEmpty, signal.turn != turn, date < signal.date { break }
                hasProviderTurn = true
                // Older Codex versions can end a failed turn with an explicitly null reply and no error event.
                let hasError = payload["error"].map { !($0 is NSNull) } ?? false
                let activity: Activity = hasError || payload["last_agent_message"] is NSNull ? .checkSession : .finished
                signal.set(activity, turn: turn ?? turnKey(row, date), date: date)
                if let final = payload["last_agent_message"] as? String { messages.add(final) }
            case "turn_aborted", "task_aborted", "turn_interrupted":
                if let turn, !signal.turn.isEmpty, signal.turn != turn, date < signal.date { break }
                hasProviderTurn = true
                signal.set(.interrupted, turn: turn ?? turnKey(row, date), date: date)
            case "turn_failed", "task_failed":
                hasProviderTurn = true
                signal.set(.checkSession, turn: turn ?? turnKey(row, date), date: date)
            case "user_message":
                if let prompt = nonempty(payload["message"]) { addCodexPrompt(prompt, row: row, date: date) }
            case "agent_message":
                if let text = nonempty(payload["message"]) { messages.add(text) }
            default: break
            }
            activityAt = max(activityAt, date)
        case "response_item":
            activityAt = max(activityAt, date)
            guard kind == "message", let role = payload["role"] as? String else { return }
            let text = visibleText(payload["content"], types: ["text", "input_text", "output_text"])
            if role == "user" {
                if !text.isEmpty { addCodexPrompt(text, row: row, date: date) }
            } else if role == "assistant" {
                messages.add(text)
                if !hasProviderTurn, !text.isEmpty, payload["phase"] as? String == "final_answer" {
                    signal.set(.finished, turn: nil, date: date)
                }
            }
        default: break
        }
    }

    private mutating func addCodexPrompt(_ prompt: String, row: Record, date: Date) {
        let text = userText(prompt)
        guard !text.isEmpty else { return }
        if firstPrompt == nil { firstPrompt = String(text.prefix(500)) }
        messages.add(text)
        if signal.activity != .running, date > signal.date {
            signal.set(.running, turn: turnKey(row, date), date: date)
        }
    }

    private mutating func consumeClaude(_ row: Record, fallbackDate: Date) {
        guard row["isSidechain"] as? Bool != true, let kind = row["type"] as? String else { return }
        if let recorded = SessionContext.claudeTranscript(row) {
            context = context?.merging(recorded) ?? recorded
        }
        let date = timestamp(row["timestamp"]) ?? fallbackDate
        cwd = nonempty(row["cwd"]) ?? cwd
        switch kind {
        case "custom-title", "ai-title":
            title = nonempty(row["customTitle"]) ?? nonempty(row["aiTitle"]) ?? title
        case "summary":
            if title == nil { title = nonempty(row["summary"]) }
        case "continued-in":
            continuedIn = (row["continuedInSessionId"] as? String).flatMap(UUID.init(uuidString:))
        case "user":
            guard row["isMeta"] as? Bool != true, row["isCompactSummary"] as? Bool != true,
                  row["isVisibleInTranscriptOnly"] as? Bool != true, let message = row["message"] as? Record else { return }
            let raw = visibleText(message["content"], types: ["text"])
            activityAt = max(activityAt, date)
            if raw.hasPrefix("[Request interrupted by user") {
                signal.set(.interrupted, turn: nil, date: date)
                return
            }
            let text = userText(raw)
            guard !text.isEmpty else { return }
            continuedIn = nil
            if firstPrompt == nil { firstPrompt = String(text.prefix(500)) }
            messages.add(text)
            signal.set(.running, turn: nonempty(row["promptId"]) ?? turnKey(row, date), date: date)
        case "assistant":
            guard let message = row["message"] as? Record else { return }
            activityAt = max(activityAt, date)
            if row["isApiErrorMessage"] as? Bool == true || row["error"] as? String != nil {
                signal.set(.checkSession, turn: nil, date: date)
                return
            }
            messages.add(visibleText(message["content"], types: ["text"]))
            if message["stop_reason"] is String { continuedIn = nil }
            switch message["stop_reason"] as? String {
            case "end_turn", "stop_sequence": signal.set(.finished, turn: nil, date: date)
            case "tool_use", "pause_turn": signal.set(.running, turn: nil, date: date)
            case "max_tokens", "refusal": signal.set(.checkSession, turn: nil, date: date)
            default: break
            }
        case "system":
            if row["subtype"] as? String == "api_error" { activityAt = max(activityAt, date) }
            if row["subtype"] as? String == "stop_hook_summary",
               row["preventedContinuation"] as? Bool == true {
                signal.set(.running, turn: nil, date: date)
            }
        default: break
        }
    }
}

func matchFullTranscript(_ chat: Chat, search: ChatSearch) -> Int? {
    let files = (chat.transcriptFile.map { [$0] } ?? []) + chat.additionalTranscriptFiles
    guard !files.isEmpty else { return nil }
    var missing = search.missingTerms(in: chat)
    var found: Set<String> = []
    for file in files {
        guard !missing.isEmpty, !Task.isCancelled, let stamp = FileStamp(file) else { continue }
        var reader = LineCursor()
        try? reader.read(file, stamp: stamp) { line in
            guard !Task.isCancelled, !missing.isEmpty, !Transcript.shouldSkip(line, source: chat.source),
                  let row = object(line) else { return }
            let message: String
            if chat.source == .codex {
                guard let payload = row["payload"] as? Record, let type = payload["type"] as? String else { return }
                if row["type"] as? String == "event_msg" {
                    switch type {
                    case "user_message": message = userText(nonempty(payload["message"]) ?? "")
                    case "agent_message": message = nonempty(payload["message"]) ?? ""
                    case "task_complete": message = nonempty(payload["last_agent_message"]) ?? ""
                    default: return
                    }
                } else {
                    guard type == "message", let role = payload["role"] as? String, role == "user" || role == "assistant" else { return }
                    let text = visibleText(payload["content"], types: ["text", "input_text", "output_text"])
                    message = role == "user" ? userText(text) : text
                }
            } else {
                guard let kind = row["type"] as? String, kind == "user" || kind == "assistant",
                      row["isSidechain"] as? Bool != true, row["isMeta"] as? Bool != true,
                      row["isCompactSummary"] as? Bool != true, row["isVisibleInTranscriptOnly"] as? Bool != true,
                      let payload = row["message"] as? Record else { return }
                let text = visibleText(payload["content"], types: ["text"])
                message = kind == "user" ? userText(text) : text
            }
            guard !message.isEmpty else { return }
            let normalized = ChatSearch.normalize(message.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            let matched = missing.filter { normalized.contains($0) }
            missing.subtract(matched)
            found.formUnion(matched)
        }
    }
    return missing.isEmpty ? search.score(for: chat, additionalText: found.joined(separator: "\n")) : nil
}

func visibleText(_ value: Any?, types: Set<String>) -> String {
    if let text = value as? String { return text }
    guard let blocks = value as? [Record] else { return "" }
    return blocks.compactMap { block -> String? in
        guard let type = block["type"] as? String, types.contains(type) else { return nil }
        return nonempty(block["text"])
    }.joined(separator: "\n")
}

func userText(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false)
        .drop(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
        .joined(separator: "\n")
        .components(separatedBy: ["<environment_context>", "<system-reminder>"].first(where: { text.contains($0) }) ?? "\u{0}")[0]
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .withoutAgentWrapper
}

private extension String {
    var withoutAgentWrapper: String {
        let prefixes = ["# AGENTS.md instructions", "<INSTRUCTIONS>", "<command-name>", "<local-command-", "<system-reminder>"]
        return prefixes.contains(where: hasPrefix) ? "" : self
    }
}

private func turnKey(_ row: Record, _ date: Date) -> String {
    nonempty(row["uuid"]) ?? "\(date.timeIntervalSince1970)"
}
