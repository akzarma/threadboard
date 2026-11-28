import Foundation

public enum ChatSource: String, CaseIterable, Codable, Sendable {
    case codex, claude

    public var name: String { self == .codex ? "Codex" : "Claude Code" }
}

public enum Lane: String, CaseIterable, Codable, Sendable {
    case toDo, inProgress, review, done, canceled, backlog

    public var title: String {
        switch self {
        case .toDo: "To Do"
        case .inProgress: "In Progress"
        case .review: "In Review"
        case .done: "Done"
        case .canceled: "Canceled"
        case .backlog: "Backlog"
        }
    }
}

public enum Activity: String, Sendable {
    case ready, running, finished, interrupted, checkSession

    var lane: Lane {
        switch self {
        case .ready: .toDo
        case .running: .inProgress
        case .finished, .interrupted, .checkSession: .review
        }
    }
}

public enum ChatDestination: Equatable, Sendable {
    case codex(thread: UUID)
    case codexRemote(thread: UUID, hostId: String)
    case claudeDesktop(session: UUID, cliSession: UUID?, archived: Bool)
    case claudeCLI(session: UUID, live: Bool)

    public var link: URL? {
        switch self {
        case .codex(let thread):
            URL(string: "codex://threads/\(thread.uuidString.lowercased())")
        case .codexRemote(let thread, let hostId):
            Self.remoteLink(thread, hostId: hostId)
        case .claudeDesktop(let session, _, let archived):
            archived ? nil : URL(string: "claude://code/continue?session=local_\(session.uuidString.lowercased())")
        case .claudeCLI:
            nil
        }
    }

    private static func remoteLink(_ thread: UUID, hostId: String) -> URL? {
        var components = URLComponents()
        components.scheme = "codex"
        components.host = "threads"
        components.path = "/\(thread.uuidString.lowercased())"
        components.queryItems = [URLQueryItem(name: "hostId", value: hostId)]
        return components.url
    }
}

public struct Chat: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: ChatSource
    public let title: String
    public let directory: String?
    public let worktreeDirectory: String?
    public let updatedAt: Date
    public let activity: Activity
    public let revision: String
    public let archived: Bool
    public let destination: ChatDestination
    public let context: SessionContext
    public let hostId: String?
    let conversation: String
    let transcriptFile: URL?
    let additionalTranscriptFiles: [URL]
    let metadataFiles: [URL]

    var historyFiles: [URL] { [transcriptFile].compactMap { $0 } + additionalTranscriptFiles + metadataFiles }

    var historyDirectories: [URL] {
        guard source == .claude else { return [] }
        return ([transcriptFile].compactMap { $0 } + additionalTranscriptFiles).map { $0.deletingPathExtension() }
    }

    public var project: String? {
        guard let directory else { return nil }
        let projectPath = directory.components(separatedBy: "/.claude/worktrees/")[0]
        let name = URL(fileURLWithPath: projectPath).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }

    public var automaticLane: Lane { archived ? .backlog : activity.lane }

    init(
        source: ChatSource, session: UUID, title: String, directory: String?, updatedAt: Date,
        activity: Activity, revision: String, archived: Bool, destination: ChatDestination, conversation: String,
        transcriptFile: URL? = nil, additionalTranscriptFiles: [URL] = [], context: SessionContext = SessionContext(),
        worktreeDirectory: String? = nil, metadataFiles: [URL] = [], hostId: String? = nil
    ) {
        self.id = "\(source.rawValue):\(hostId.map { $0 + ":" } ?? "")\(session.uuidString.lowercased())"
        self.source = source
        self.title = title
        self.directory = directory
        self.worktreeDirectory = worktreeDirectory
        self.updatedAt = updatedAt
        self.activity = activity
        self.revision = revision
        self.archived = archived
        self.destination = destination
        self.context = context
        self.hostId = hostId
        self.conversation = conversation
        self.transcriptFile = transcriptFile
        self.additionalTranscriptFiles = additionalTranscriptFiles
        self.metadataFiles = metadataFiles
    }
}

public struct BoardState: Codable, Sendable {
    private struct Placement: Codable, Sendable {
        let lane: Lane
        let revision: String
        let date: Date
    }

    private struct UndoEntry: Codable, Sendable {
        let action: String
        let placements: [String: Placement]
        let order: [Lane: [String]]
        let clearedRevisions: [String: String]
    }

    private var placements: [String: Placement] = [:]
    private var order: [Lane: [String]] = [:]
    private var clearedRevisions: [String: String] = [:]
    private var undoHistory: [UndoEntry] = []

    public var undoCount: Int { undoHistory.count }
    public var undoAction: String? { undoHistory.last?.action }

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case placements, order, clearedRevisions, undoHistory
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        placements = try values.decodeIfPresent([String: Placement].self, forKey: .placements) ?? [:]
        order = try values.decodeIfPresent([Lane: [String]].self, forKey: .order) ?? [:]
        clearedRevisions = try values.decodeIfPresent([String: String].self, forKey: .clearedRevisions) ?? [:]
        undoHistory = Array(((try? values.decode([UndoEntry].self, forKey: .undoHistory)) ?? []).suffix(5))
    }

    public func isCleared(_ chat: Chat) -> Bool {
        clearedRevisions[chat.id] == chat.revision
    }

    public func hasExpiredClear(_ chat: Chat) -> Bool {
        guard let revision = clearedRevisions[chat.id] else { return false }
        return revision != chat.revision
    }

    public mutating func removeExpiredClears(for chats: [Chat]) {
        for chat in chats where hasExpiredClear(chat) {
            clearedRevisions.removeValue(forKey: chat.id)
        }
    }

    public mutating func resetProviderOverrides(_ id: String) {
        placements.removeValue(forKey: id)
        clearedRevisions.removeValue(forKey: id)
        removeFromOrder(id)
    }

    public func lane(for chat: Chat) -> Lane {
        guard let placement = placements[chat.id] else { return chat.automaticLane }
        if placement.lane == .backlog || placement.lane == .canceled || placement.revision == chat.revision {
            return placement.lane
        }
        return chat.automaticLane
    }

    public func isManual(_ chat: Chat) -> Bool {
        guard let placement = placements[chat.id] else { return false }
        return placement.lane == .backlog || placement.lane == .canceled || placement.revision == chat.revision
    }

    public func date(for chat: Chat) -> Date {
        guard isManual(chat), let placement = placements[chat.id] else { return chat.updatedAt }
        return max(chat.updatedAt, placement.date)
    }

    public mutating func move(_ chat: Chat, to lane: Lane, before anchor: String?, in chats: [Chat], now: Date = Date()) {
        guard anchor != chat.id else { return }
        remember("Move to \(lane.title)")
        clearedRevisions.removeValue(forKey: chat.id)
        var ids = ordered(chats, in: lane).map(\.id).filter { $0 != chat.id }
        if let anchor, let index = ids.firstIndex(of: anchor) { ids.insert(chat.id, at: index) }
        else { ids.append(chat.id) }
        removeFromOrder(chat.id)
        order[lane] = ids
        placements[chat.id] = Placement(lane: lane, revision: chat.revision, date: now)
    }

    public mutating func followApp(_ chat: Chat) {
        guard placements[chat.id] != nil || clearedRevisions[chat.id] != nil else { return }
        remember("Follow App Status")
        clearedRevisions.removeValue(forKey: chat.id)
        placements.removeValue(forKey: chat.id)
        removeFromOrder(chat.id)
    }

    public mutating func clear(_ chats: [Chat], in lane: Lane) {
        guard lane == .done || lane == .canceled else { return }
        let cards = chats.filter { !isCleared($0) && self.lane(for: $0) == lane }
        guard !cards.isEmpty else { return }
        remember("Clear \(lane.title)")
        let ids = Set(cards.map(\.id))
        for chat in cards {
            clearedRevisions[chat.id] = chat.revision
            placements.removeValue(forKey: chat.id)
        }
        for target in Lane.allCases { order[target]?.removeAll { ids.contains($0) } }
    }

    public mutating func undo() -> Bool {
        guard let entry = undoHistory.popLast() else { return false }
        placements = entry.placements
        order = entry.order
        clearedRevisions = entry.clearedRevisions
        return true
    }

    public func ordered(_ chats: [Chat], in lane: Lane) -> [Chat] {
        let positions = Dictionary((order[lane] ?? []).enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return chats.filter { !isCleared($0) && self.lane(for: $0) == lane }.sorted { left, right in
            if left.updatedAt != right.updatedAt { return left.updatedAt > right.updatedAt }
            let leftPosition = positions[left.id]
            let rightPosition = positions[right.id]
            if let leftPosition, let rightPosition { return leftPosition < rightPosition }
            if (leftPosition == nil) != (rightPosition == nil) { return leftPosition != nil }
            return left.id < right.id
        }
    }

    private mutating func removeFromOrder(_ id: String) {
        for lane in Lane.allCases { order[lane]?.removeAll { $0 == id } }
    }

    private mutating func remember(_ action: String) {
        undoHistory.append(UndoEntry(action: action, placements: placements, order: order, clearedRevisions: clearedRevisions))
        if undoHistory.count > 5 { undoHistory.removeFirst(undoHistory.count - 5) }
    }
}

public struct BoardStore: Sendable {
    public let file: URL

    public init(file: URL) { self.file = file }

    public func load() throws -> BoardState {
        do { return try JSONDecoder().decode(BoardState.self, from: Data(contentsOf: file)) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return BoardState()
        }
    }

    public func save(_ board: BoardState) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try JSONEncoder().encode(board).write(to: file, options: .atomic)
    }
}

public enum DateFilter: String, CaseIterable, Codable, Sendable {
    case twoDays, sevenDays, allTime

    public var title: String {
        switch self {
        case .twoDays: "Last 2 days"
        case .sevenDays: "Last 7 days"
        case .allTime: "All time"
        }
    }

    public func includes(_ date: Date, now: Date = Date()) -> Bool {
        switch self {
        case .twoDays: now.timeIntervalSince(date) <= 2 * 86_400
        case .sevenDays: now.timeIntervalSince(date) <= 7 * 86_400
        case .allTime: true
        }
    }
}

public struct ChatSearch: Sendable {
    private let terms: [String]
    public var isEmpty: Bool { terms.isEmpty }

    public init(_ query: String) {
        terms = String(query.prefix(1024)).split(separator: "\"", omittingEmptySubsequences: false).enumerated().flatMap { index, part in
            let normalized = Self.normalize(String(part)).trimmingCharacters(in: .whitespacesAndNewlines)
            if index.isMultiple(of: 2) { return normalized.split(whereSeparator: \.isWhitespace).map(String.init) }
            return normalized.isEmpty ? [] : [normalized]
        }
    }

    public func score(for chat: Chat) -> Int? {
        score(for: chat, additionalText: "")
    }

    func score(for chat: Chat, additionalText: String) -> Int? {
        if terms.isEmpty { return 0 }
        let title = Self.normalize(chat.title)
        let metadata = Self.normalize("\(chat.source.name) \(chat.directory ?? "") \(chat.id)")
        var score = 0
        for term in terms {
            if title.contains(term) { score += title.hasPrefix(term) ? 4 : 3 }
            else if metadata.contains(term) { score += 2 }
            else if chat.conversation.contains(term) || additionalText.contains(term) { score += 1 }
            else { return nil }
        }
        return score
    }

    func missingTerms(in chat: Chat) -> Set<String> {
        let title = Self.normalize(chat.title)
        let metadata = Self.normalize("\(chat.source.name) \(chat.directory ?? "") \(chat.id)")
        return Set(terms.filter { !title.contains($0) && !metadata.contains($0) && !chat.conversation.contains($0) })
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
