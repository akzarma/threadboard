import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct SessionLocations: Sendable {
    public let codex: URL
    public let claude: URL
    public let claudeDesktop: URL

    public init(codex: URL, claude: URL, claudeDesktop: URL) {
        self.codex = codex
        self.claude = claude
        self.claudeDesktop = claudeDesktop
    }

    public static func standard(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Self {
        func folder(_ variable: String, _ fallback: String) -> URL {
            if let path = environment[variable], path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
            return home.appendingPathComponent(fallback, isDirectory: true)
        }
        #if os(macOS)
        let desktop = "Library/Application Support/Claude"
        #else
        let desktop = ".config/Claude"
        #endif
        return Self(
            codex: folder("CODEX_HOME", ".codex"),
            claude: folder("CLAUDE_CONFIG_DIR", ".claude"),
            claudeDesktop: home.appendingPathComponent(desktop, isDirectory: true)
        )
    }
}

public struct SessionSnapshot: Sendable {
    public let chats: [Chat]
    public let unreadableSources: Set<ChatSource>
}

public actor SessionReader {
    private let locations: SessionLocations
    private var transcripts: [URL: Transcript] = [:]
    private var titleReader = LineCursor()
    private var codexTitles: [UUID: String] = [:]
    private var visited: Set<URL> = []
    private var unreadable: Set<ChatSource> = []
    private var desktopEntries: [URL: (stamp: FileStamp, entry: ClaudeDesktopEntry?)] = [:]

    public init(locations: SessionLocations = .standard()) { self.locations = locations }

    public func destination(for chat: Chat) -> ChatDestination? {
        guard chat.source == .claude else { return chat.destination }
        let index = ClaudeDesktopIndex(claudeMetadata())
        switch chat.destination {
        case .claudeDesktop(let session, _, _):
            return index.entries.values.first { $0.session == session }?.destination
        case .claudeCLI(let session, _):
            return index.owners[session].flatMap { index.entries[$0]?.destination }
        case .codex, .codexRemote:
            return nil
        }
    }

    public func refresh(now: Date = Date()) -> SessionSnapshot {
        visited.removeAll(keepingCapacity: true)
        unreadable.removeAll()
        let chats = (readCodex(now: now) + readClaude(now: now)).sorted { $0.id < $1.id }
        transcripts = transcripts.filter { visited.contains($0.key) }
        return SessionSnapshot(chats: chats, unreadableSources: unreadable)
    }

    public nonisolated func searchHistory(_ chats: [Chat], query: ChatSearch) async -> [String: Int] {
        var result: [String: Int] = [:]
        let missing = chats.filter { query.score(for: $0) == nil }
        for chat in missing where chat.transcriptFile != nil {
            if Task.isCancelled { return [:] }
            if let score = matchFullTranscript(chat, search: query) { result[chat.id] = score }
        }
        let historyOnly = missing.filter { $0.source == .codex && $0.transcriptFile == nil }
        if !historyOnly.isEmpty, !Task.isCancelled {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: locations.codex, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            )) ?? []
            let ids = Set(historyOnly.compactMap { chat -> UUID? in
                if case .codex(let id) = chat.destination { return id }
                return nil
            })
            let bodies = CodexHistory(files: files).messages(for: ids, query: query, chats: historyOnly)
            for (id, score) in bodies { result[id] = score }
        }
        return result
    }

    private func readCodex(now: Date) -> [Chat] {
        let home = locations.codex
        let history = CodexHistory(files: children(of: home, source: .codex))
        let index = home.appendingPathComponent("session_index.jsonl")
        if let stamp = FileStamp(index) {
            if titleReader.shouldReset(for: stamp) {
                titleReader = LineCursor()
                codexTitles = [:]
            }
            do {
                try titleReader.read(index, stamp: stamp) { line in
                    if let row = object(line), let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)),
                       let title = nonempty(row["thread_name"]) { codexTitles[id] = title }
                }
            } catch { unreadable.insert(.codex) }
        }

        var logs: [UUID: (URL, Bool)] = [:]
        for (folder, archived) in [("sessions", false), ("archived_sessions", true)] {
            for file in files(in: home.appendingPathComponent(folder), source: .codex, depth: 4, ext: "jsonl") {
                let filename = file.deletingPathExtension().lastPathComponent
                guard filename.hasPrefix("rollout-"), let id = UUID(uuidString: String(filename.suffix(36))) else { continue }
                if logs[id] == nil { logs[id] = (file, archived) }
            }
        }

        let ids = Set(logs.keys).union(history.entries.keys)
        return ids.compactMap { id in
            let entry = history.entries[id]
            guard entry?.visible != false else { return nil }
            let log = logs[id]
            let parsed = log.flatMap { readTranscript($0.0, source: .codex) }
            let indexed = history.signals[id]
            guard parsed?.excluded != true,
                  entry?.hasPrompt == true || parsed?.firstPrompt != nil || indexed != nil || codexTitles[id] != nil else { return nil }
            let archived = entry?.archived == true || log?.1 == true
            var signal = parsed?.signal ?? TurnSignal()
            if let indexed, signal.activity == .ready || indexed.date > signal.date
                || (indexed.turn == signal.turn && signal.activity == .running && indexed.activity != .running) {
                signal = indexed
            }
            let date = max(entry?.date ?? .distantPast, signal.date, parsed?.activityAt ?? .distantPast)
            let activity = staleAdjusted(signal.activity, since: max(signal.date, parsed?.activityAt ?? .distantPast,
                log.flatMap { FileStamp($0.0)?.modified } ?? .distantPast), now: now)
            return Chat(
                source: .codex, session: id, title: displayTitle(codexTitles[id], entry?.title, parsed?.firstPrompt),
                directory: parsed?.cwd ?? entry?.cwd, updatedAt: date, activity: activity,
                revision: signal.revision, archived: archived, destination: .codex(thread: id),
                conversation: parsed?.searchText ?? "", transcriptFile: log?.0,
                context: (entry?.context ?? SessionContext()).merging(parsed?.context ?? SessionContext()),
                worktreeDirectory: entry?.cwd ?? parsed?.cwd
            )
        }
    }

    private func readClaude(now: Date) -> [Chat] {
        let home = locations.claude
        let index = ClaudeDesktopIndex(claudeMetadata())
        let live = liveClaudeSessions(in: home.appendingPathComponent("sessions"))
        var logs: [UUID: URL] = [:]
        for file in files(in: home.appendingPathComponent("projects"), source: .claude, depth: 1, ext: "jsonl") {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            if let current = logs[id],
               (FileStamp(current)?.modified ?? .distantPast) >= (FileStamp(file)?.modified ?? .distantPast) { continue }
            logs[id] = file
        }

        let desktop = index.entries
        var related: [UUID: [UUID]] = [:]
        for alias in logs.keys { related[index.owners[alias] ?? alias, default: []].append(alias) }

        return Set(related.keys).union(desktop.keys).compactMap { id in
            let entry = desktop[id]
            let transcripts = (related[id] ?? []).sorted { $0.uuidString < $1.uuidString }.compactMap { alias -> (alias: UUID, file: URL, parsed: Transcript)? in
                guard let file = logs[alias], let transcript = readTranscript(file, source: .claude) else { return nil }
                return (alias, file, transcript)
            }
            let current = transcripts.first(where: { $0.alias == id })
                ?? transcripts.max(by: { $0.parsed.lastActivity < $1.parsed.lastActivity })
            let parsed = current?.parsed
            let log = current?.file
            if entry == nil, let next = parsed?.continuedIn, next != id, let file = logs[next],
               readTranscript(file, source: .claude)?.firstPrompt != nil { return nil }
            guard parsed?.firstPrompt != nil || entry != nil else { return nil }
            let latest = transcripts.map { $0.parsed.lastActivity }.max() ?? .distantPast
            let date = current?.alias == id && latest > .distantPast ? latest : max(entry?.date ?? .distantPast, latest)
            var signal = parsed?.signal ?? TurnSignal()
            if let entry, entry.interrupted, live[id] == nil, entry.date >= signal.date {
                signal.set(.interrupted, turn: nil, date: entry.date)
            } else if signal.activity == .ready, let entry, entry.completedTurns > 0 {
                signal.set(.finished, turn: "desktop-\(entry.completedTurns)", date: entry.date)
            }
            var activity = staleAdjusted(signal.activity, since: max(signal.date, parsed?.activityAt ?? .distantPast,
                log.flatMap { FileStamp($0)?.modified } ?? .distantPast), now: now)
            if let runtime = live[id], runtime.date >= signal.date.addingTimeInterval(-1) {
                switch runtime.status {
                case "working", "running", "busy":
                    // A finished persisted turn is more useful than the runtime's briefly lagging working state.
                    if signal.activity != .finished || runtime.date > signal.date.addingTimeInterval(2) { activity = .running }
                case "waiting", "needs_input", "blocked":
                    if signal.activity == .running { activity = .checkSession }
                case "idle":
                    if signal.activity == .running { activity = .checkSession }
                default: break
                }
            }
            let destination = entry?.destination ?? .claudeCLI(session: id, live: live[id] != nil)
            let recordedContext = parsed?.context ?? SessionContext()
            let context = entry.map { recordedContext.merging($0.context) }
                ?? SessionContext(surface: .terminal, location: .local).merging(recordedContext)
            let revision = activity == .running && signal.activity != .running
                ? "\(signal.turn):\(Activity.running.rawValue)" : signal.revision
            return Chat(
                source: .claude, session: id, title: displayTitle(entry?.title, parsed?.title, parsed?.firstPrompt),
                directory: entry?.cwd ?? parsed?.cwd, updatedAt: date, activity: activity,
                revision: revision, archived: entry?.archived ?? false, destination: destination,
                conversation: transcripts.count == 1 ? transcripts[0].parsed.searchText
                    : transcripts.map { $0.parsed.searchText }.joined(separator: "\n"), transcriptFile: log,
                additionalTranscriptFiles: transcripts.map(\.file).filter { $0 != log }, context: context,
                worktreeDirectory: entry?.worktreePath ?? parsed?.cwd,
                metadataFiles: entry.map { [$0.file] } ?? []
            )
        }
    }

    private func claudeMetadata() -> [ClaudeDesktopEntry] {
        let urls = files(
            in: locations.claudeDesktop.appendingPathComponent("claude-code-sessions"),
            source: .claude, depth: 2, ext: "json"
        )
        let retained = Set(urls)
        desktopEntries = desktopEntries.filter { retained.contains($0.key) }
        return urls.compactMap { url in
            guard let stamp = FileStamp(url) else { return nil }
            if desktopEntries[url]?.stamp != stamp {
                desktopEntries[url] = (stamp, ClaudeDesktopEntry(file: url))
            }
            return desktopEntries[url]?.entry
        }
    }

    private func liveClaudeSessions(in directory: URL) -> [UUID: (status: String, date: Date)] {
        var result: [UUID: (String, Date)] = [:]
        for file in children(of: directory, source: .claude) where file.pathExtension == "json" {
            guard FileStamp(file) != nil, let row = object(at: file, limit: 64 * 1024),
                  let id = (row["sessionId"] as? String).flatMap(UUID.init(uuidString:)),
                  let pid = row["pid"] as? Int32, pid > 1,
                  kill(pid, 0) == 0 || errno == EPERM else { continue }
            let status = nonempty(row["status"]) ?? ""
            let date = timestamp(row["statusUpdatedAt"]) ?? timestamp(row["updatedAt"]) ?? .distantPast
            guard date >= (result[id]?.1 ?? .distantPast) else { continue }
            result[id] = (status, date)
        }
        return result
    }

    private func readTranscript(_ url: URL, source: ChatSource) -> Transcript? {
        visited.insert(url)
        guard let stamp = FileStamp(url) else { return transcripts[url] }
        // Mutate in place so a large search buffer isn't copied on every append.
        if transcripts[url] == nil { transcripts[url] = Transcript() }
        do {
            try transcripts[url]?.update(url, stamp: stamp, source: source)
        } catch {
            unreadable.insert(source)
        }
        return transcripts[url]
    }

    private func children(of directory: URL, source: ChatSource) -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: .skipsHiddenFiles
            )
        } catch let error as NSError {
            if error.domain != NSCocoaErrorDomain || ![NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) {
                unreadable.insert(source)
            }
            return []
        }
    }

    private func files(in directory: URL, source: ChatSource, depth: Int, ext: String) -> [URL] {
        children(of: directory, source: source).flatMap { url -> [URL] in
            guard let props = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  props.isSymbolicLink != true else { return [] }
            if props.isDirectory == true, depth > 0 {
                return files(in: url, source: source, depth: depth - 1, ext: ext)
            }
            return props.isRegularFile == true && url.pathExtension == ext ? [url] : []
        }
    }
}

private struct ClaudeDesktopEntry {
    let file: URL
    let session: UUID
    let context: SessionContext
    let cliSession: UUID?
    let handles: [UUID]
    let lineage: [UUID]
    let title: String?
    let cwd: String?
    let worktreePath: String?
    let created: Date
    let date: Date
    let archived: Bool
    let interrupted: Bool
    let completedTurns: Int

    var destination: ChatDestination {
        .claudeDesktop(session: session, cliSession: cliSession, archived: archived)
    }

    init?(file: URL) {
        let name = file.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("local_"), let session = UUID(uuidString: String(name.dropFirst(6))),
              let row = object(at: file), (row["sessionId"] as? String)?.lowercased() == name.lowercased() else { return nil }
        self.session = session
        self.file = file
        context = .claudeDesktop(row)
        cliSession = (row["cliSessionId"] as? String).flatMap(UUID.init(uuidString:))
        handles = [session, cliSession, (row["unarchivedCliSessionId"] as? String).flatMap(UUID.init(uuidString:))].compactMap { $0 }
        let edges = (row["rewindEdges"] as? [Record] ?? []).flatMap { edge in [edge["parent"], edge["child"]].compactMap { $0 as? String } }
        let lists = ["priorCliSessionIds", "overflowCliSessionIds", "givenUpCliSessionIds"].flatMap { row[$0] as? [String] ?? [] }
        let singles = ["preClearCliSessionId", "historyOnlyCliSessionId", "lastAssistantCliSessionId"].compactMap { row[$0] as? String }
        lineage = (singles + lists + edges).compactMap(UUID.init(uuidString:))
        title = nonempty(row["title"])
        cwd = nonempty(row["originCwd"]) ?? nonempty(row["cwd"])
        worktreePath = nonempty(row["worktreePath"]) ?? nonempty(row["cwd"])
        created = timestamp(row["createdAt"]) ?? .distantPast
        date = timestamp(row["lastActivityAt"]) ?? created
        archived = row["isArchived"] as? Bool ?? false
        interrupted = row["interruptedAwaitingPerson"] as? Bool ?? false
        completedTurns = row["completedTurns"] as? Int ?? 0
    }
}

private struct ClaudeDesktopIndex {
    let entries: [UUID: ClaudeDesktopEntry]
    let owners: [UUID: UUID]

    init(_ metadata: [ClaudeDesktopEntry]) {
        var entries: [UUID: ClaudeDesktopEntry] = [:]
        for entry in metadata.sorted(by: { ($0.date, $0.session.uuidString) > ($1.date, $1.session.uuidString) }) {
            let key = entry.cliSession ?? entry.session
            if entries[key] == nil { entries[key] = entry }
        }
        let claimants = entries.sorted { ($0.value.created, $0.key.uuidString) < ($1.value.created, $1.key.uuidString) }
        var owners = Dictionary(uniqueKeysWithValues: entries.keys.map { ($0, $0) })
        for (key, entry) in claimants { for alias in entry.handles where owners[alias] == nil { owners[alias] = key } }
        for (key, entry) in claimants { for alias in entry.lineage where owners[alias] == nil { owners[alias] = key } }
        self.entries = entries
        self.owners = owners
    }
}

private func staleAdjusted(_ activity: Activity, since: Date, now: Date) -> Activity {
    activity == .running && now.timeIntervalSince(since) > 60 * 60 ? .checkSession : activity
}
