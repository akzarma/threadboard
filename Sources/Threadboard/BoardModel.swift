#if os(macOS)
import AppKit
import Foundation
import Observation
import ThreadboardCore

@MainActor
@Observable
final class BoardModel {
    private(set) var chats: [Chat] = []
    private(set) var board = BoardState()
    private(set) var unreadableSources: Set<ChatSource> = []
    private(set) var hasLoaded = false
    private(set) var isRefreshing = false
    private(set) var storageProblem: String?
    var openProblem: String?
    var selectedChat: Chat?
    var pendingAction: ChatActionRequest?
    var operationProblem: String?
    private(set) var operationMessage: String?
    private(set) var isPreparingAction = false
    private(set) var isPerformingAction = false
    private(set) var disk = StorageSnapshot()
    private(set) var isRefreshingStorage = false
    private(set) var remoteProblems: [String: String] = [:]
    private(set) var connectedRemoteHosts: Set<String> = []

    var visibleChats: [Chat] { chats.filter { !board.isCleared($0) } }
    var undoTitle: String { board.undoAction.map { "Undo \($0)" } ?? "Undo Board Action" }

    @ObservationIgnored var hoveredCardID: String?
    @ObservationIgnored var focusedCardID: String?

    @ObservationIgnored private let reader = SessionReader()
    @ObservationIgnored private let store: BoardStore
    @ObservationIgnored private var canSave = true
    @ObservationIgnored private var isOpening = false
    @ObservationIgnored private let storageReader = StorageReader()
    @ObservationIgnored private let providerActions = ProviderActions()
    @ObservationIgnored private var localChats: [Chat] = []
    @ObservationIgnored private var remoteChats: [String: [Chat]] = [:]

    init() {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Threadboard", isDirectory: true)
        store = BoardStore(file: folder.appendingPathComponent("board.json"))
        do {
            board = try store.load()
        } catch {
            canSave = false
            storageProblem = "Couldn’t read your saved board. Card changes will last until you quit."
        }
    }

    func run() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(4)) }
            catch { return }
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let snapshot = await reader.refresh()
        guard !Task.isCancelled else { return }
        localChats = snapshot.chats + localChats.filter { old in
            snapshot.unreadableSources.contains(old.source) && !snapshot.chats.contains { $0.id == old.id }
        }
        publishChats()
        if unreadableSources != snapshot.unreadableSources { unreadableSources = snapshot.unreadableSources }
        if !hasLoaded { hasLoaded = true }
    }

    func runRemote() async {
        for await update in RemoteSessionReader().updates() {
            guard !Task.isCancelled else { return }
            if let received = update.chats {
                let known = Set(received.map(\.id))
                remoteChats[update.hostId] = received + (update.partial ? (remoteChats[update.hostId] ?? []).filter { !known.contains($0.id) } : [])
                if !connectedRemoteHosts.contains(update.hostId) { connectedRemoteHosts.insert(update.hostId) }
                publishChats()
            } else if connectedRemoteHosts.contains(update.hostId) {
                connectedRemoteHosts.remove(update.hostId)
            }
            if let problem = update.problem {
                if remoteProblems[update.hostId] != problem { remoteProblems[update.hostId] = problem }
            } else if remoteProblems[update.hostId] != nil { remoteProblems.removeValue(forKey: update.hostId) }
        }
    }

    private func publishChats() {
        let updated = (localChats + remoteChats.values.flatMap { $0 }).sorted { $0.id < $1.id }
        let resumed = updated.filter { board.hasExpiredClear($0) }
        if !resumed.isEmpty {
            board.removeExpiredClears(for: resumed)
            persist()
        }
        if updated != chats { chats = updated }
    }

    func runStorage() async {
        while !Task.isCancelled {
            if hasLoaded {
                await refreshStorage()
                do { try await Task.sleep(for: .seconds(600)) }
                catch { return }
            } else {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    func refreshStorage(force: Bool = false) async {
        guard hasLoaded, !isRefreshingStorage, !Task.isCancelled else { return }
        isRefreshingStorage = true
        defer { isRefreshingStorage = false }
        if force { await storageReader.invalidate() }
        let reader = storageReader
        let cards = chats
        let worker = Task.detached(priority: .utility) { await reader.read(cards) }
        let snapshot = await withTaskCancellationHandler {
            await worker.value
        } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return }
        disk = snapshot
    }

    func requestAction(_ action: ChatManagementAction, for chat: Chat) {
        guard !isPreparingAction, !isPerformingAction, pendingAction == nil else { return }
        operationProblem = nil
        operationMessage = nil
        if case .provider = action, !ProviderActions.supportsNative(chat) {
            pendingAction = ChatActionRequest(chat: chat, action: action, cleanup: nil)
            return
        }
        isPreparingAction = true
        Task {
            defer { isPreparingAction = false }
            do {
                let snapshot = await reader.refresh()
                let current = try currentChat(chat, in: snapshot)
                let plan: WorktreeCleanupPlan?
                if case .cleanup = action {
                    plan = try await storageReader.prepareCleanup(chat: current, chats: snapshot.chats)
                } else {
                    guard current.activity != .running, current.activity != .checkSession else { throw ProviderActionFailure.active }
                    plan = nil
                }
                pendingAction = ChatActionRequest(chat: current, action: action, cleanup: plan)
            } catch { operationProblem = error.localizedDescription }
        }
    }

    func confirmAction(_ request: ChatActionRequest) {
        guard pendingAction?.id == request.id, !isPerformingAction, !request.manual else { return }
        pendingAction = nil
        isPerformingAction = true
        operationMessage = "\(request.action.title)…"
        Task {
            defer { isPerformingAction = false }
            do {
                let snapshot = await reader.refresh()
                let current = try currentChat(request.chat, in: snapshot)
                guard current.revision == request.chat.revision else {
                    throw StorageFailure("The chat changed after confirmation. Review it again before continuing.")
                }
                switch request.action {
                case .cleanup:
                    guard let plan = request.cleanup else { throw StorageFailure("The worktree needs to be reviewed again.") }
                    try await storageReader.cleanup(plan, chat: current, chats: snapshot.chats)
                    operationMessage = "Worktree removed; chat history and saved Git refs are kept. Disk estimates will refresh."
                case .provider(let action):
                    try await providerActions.perform(action, on: current)
                    board.resetProviderOverrides(current.id)
                    persist()
                    operationMessage = "Codex confirmed the \(action.rawValue) action."
                }
                await refresh()
                await refreshStorage()
            } catch {
                operationMessage = nil
                operationProblem = error.localizedDescription
            }
        }
    }

    func openProviderChat(_ chat: Chat) async throws {
        try await ChatLauncher.open(await reader.destination(for: chat))
    }

    private func currentChat(_ chat: Chat, in snapshot: SessionSnapshot) throws -> Chat {
        guard !snapshot.unreadableSources.contains(chat.source),
              let current = snapshot.chats.first(where: { $0.id == chat.id }) else {
            throw StorageFailure("The current chat couldn’t be verified. Refresh and check its provider before trying again.")
        }
        return current
    }

    func move(_ id: String, to lane: Lane, before anchor: String? = nil) {
        guard let chat = chats.first(where: { $0.id == id }), anchor != id else { return }
        board.move(chat, to: lane, before: anchor, in: chats)
        persist()
    }

    func followApp(_ id: String) {
        guard let chat = chats.first(where: { $0.id == id }) else { return }
        board.followApp(chat)
        persist()
    }

    func undo() {
        guard board.undo() else { return }
        persist()
    }

    func clear(_ cards: [Chat], in lane: Lane) {
        guard lane == .done || lane == .canceled else { return }
        let revisions = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0.revision) })
        let targets = chats.filter {
            revisions[$0.id] == $0.revision && !board.isCleared($0) && board.lane(for: $0) == lane
        }
        guard !targets.isEmpty else { return }
        board.clear(targets, in: lane)
        for chat in targets { leaveCard(chat.id) }
        persist()
    }

    func searchHistory(_ chats: [Chat], query: ChatSearch) async -> [String: Int] {
        await reader.searchHistory(chats, query: query)
    }

    func open(_ chat: Chat) {
        guard !isOpening else { return }
        isOpening = true
        Task {
            defer { isOpening = false }
            do {
                let destination = await reader.destination(for: chat)
                try await ChatLauncher.open(destination)
            }
            catch { selectedChat = chat }
        }
    }

    func perform(_ command: CardCommand, on id: String) -> Bool {
        guard let chat = chats.first(where: { $0.id == id }),
              !board.isCleared(chat),
              command.isAvailable(source: chat.source, lane: board.lane(for: chat), isManual: board.isManual(chat)) else { return false }
        if let lane = command.lane {
            move(id, to: lane)
        } else {
            switch command {
            case .open: open(chat)
            case .find: selectedChat = chat
            case .followApp: followApp(id)
            default: return false
            }
        }
        return true
    }

    func handleCardKey(_ characters: String) -> Bool {
        guard selectedChat == nil, openProblem == nil, pendingAction == nil, !isPerformingAction, !isPreparingAction,
              let id = hoveredCardID ?? focusedCardID,
              let command = CardCommand.shortcut(characters) else { return false }
        return perform(command, on: id)
    }

    func leaveCard(_ id: String) {
        if hoveredCardID == id { hoveredCardID = nil }
        if focusedCardID == id { focusedCardID = nil }
    }

    func create(_ source: ChatSource) {
        Task {
            do { try await ChatLauncher.create(source) }
            catch { openProblem = "Install or update \(source.name) and try again." }
        }
    }

    private func persist() {
        guard canSave else { return }
        do {
            try store.save(board)
            storageProblem = nil
        } catch {
            storageProblem = "Couldn’t save your board. Card changes will last until you quit."
        }
    }
}
#endif
