import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct DiskEstimate: Equatable, Sendable {
    public let bytes: UInt64
    public let partial: Bool
    public let checkedAt: Date

    public var label: String {
        if partial && bytes == 0 { return "Unavailable" }
        return "≈" + ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    static func total(_ values: [Self], partial: Bool = false) -> Self {
        Self(bytes: values.reduce(0) { $0 &+ $1.bytes }, partial: partial || values.contains { $0.partial }, checkedAt: Date())
    }
}

public struct ChatDiskUsage: Equatable, Sendable {
    public let history: DiskEstimate?
    public let worktree: WorktreeIdentity?
    public let worktreeSize: DiskEstimate?
    public let sharedChats: Int

    public var label: String {
        let history = history.map { "\($0.label) chat" } ?? "Shared chat index"
        guard worktree != nil else { return history }
        return history + " · " + (worktreeSize.map { "\($0.label) tree" } ?? "Tree size unavailable")
    }
}

public struct StorageSnapshot: Equatable, Sendable {
    public let chats: [String: ChatDiskUsage]
    public let allLocal: DiskEstimate?
    public let worktrees: DiskEstimate?
    public let chatData: DiskEstimate?
    public let codex: DiskEstimate?
    public let claude: DiskEstimate?
    public let checkedAt: Date?

    public init() {
        chats = [:]
        allLocal = nil
        worktrees = nil
        chatData = nil
        codex = nil
        claude = nil
        checkedAt = nil
    }

    init(chats: [String: ChatDiskUsage], allLocal: DiskEstimate, worktrees: DiskEstimate,
         chatData: DiskEstimate, codex: DiskEstimate, claude: DiskEstimate) {
        self.chats = chats
        self.allLocal = allLocal
        self.worktrees = worktrees
        self.chatData = chatData
        self.codex = codex
        self.claude = claude
        checkedAt = Date()
    }
}

public actor StorageReader {
    private let locations: SessionLocations
    private var inspections: [String: (date: Date, identity: WorktreeIdentity?)] = [:]
    private var sizes: [URL: DiskEstimate] = [:]
    private var managedCandidates: (date: Date, paths: [ChatSource: Set<String>], areas: [ChatSource: Set<URL>], partial: Bool)?

    public init(locations: SessionLocations = .standard()) { self.locations = locations }

    public func invalidate(_ root: URL? = nil) {
        managedCandidates = nil
        if let root {
            inspections = inspections.filter { $0.value.identity?.root != root }
            sizes.removeValue(forKey: root)
        } else {
            inspections.removeAll()
            sizes.removeAll()
        }
    }

    public func prepareCleanup(chat: Chat, chats: [Chat]) async throws -> WorktreeCleanupPlan {
        try await WorktreeInspector.prepare(chat: chat, chats: chats)
    }

    public func cleanup(_ plan: WorktreeCleanupPlan, chat: Chat, chats: [Chat]) async throws {
        try await WorktreeInspector.remove(plan, chat: chat, chats: chats)
        invalidate(plan.worktree.root)
    }

    public func read(_ chats: [Chat]) async -> StorageSnapshot {
        let started = Date()
        let deadline = started.addingTimeInterval(35)
        var identities: [String: WorktreeIdentity] = [:]
        var directoryIdentities: [String: WorktreeIdentity] = [:]
        var incomplete = false
        let managed = discoverManaged(chats)
        incomplete = managed.partial
        let directories = Set(chats.filter { $0.context.location == .local }.compactMap { $0.worktreeDirectory ?? $0.directory })
            .union(managed.paths.values.flatMap { $0 })
        for directory in directories.sorted() {
            if Task.isCancelled { return StorageSnapshot() }
            if let cached = inspections[directory], started.timeIntervalSince(cached.date) < 3600 {
                if let identity = cached.identity { directoryIdentities[directory] = identity }
            } else if Date() < deadline {
                let identity = await WorktreeInspector.inspect(directory)
                inspections[directory] = (Date(), identity)
                if let identity { directoryIdentities[directory] = identity }
            } else { incomplete = true }
        }
        for chat in chats where chat.context.location == .local {
            if let directory = chat.worktreeDirectory ?? chat.directory, let identity = directoryIdentities[directory] {
                identities[chat.id] = identity
            }
        }
        var rootsByProvider: [ChatSource: Set<URL>] = [:]
        for chat in chats {
            if let root = identities[chat.id]?.root { rootsByProvider[chat.source, default: []].insert(root) }
        }
        for (source, paths) in managed.paths {
            for path in paths {
                if let root = directoryIdentities[path]?.root { rootsByProvider[source, default: []].insert(root) }
            }
        }
        let roots = Set(rootsByProvider.values.flatMap { $0 })
        let treeFolders = roots.union(managed.areas.values.flatMap { $0 })
        for root in roots.sorted(by: { $0.path < $1.path }) {
            if Task.isCancelled { return StorageSnapshot() }
            _ = measureDirectory(root, deadline: deadline)
        }
        for area in treeFolders.subtracting(roots) { _ = measureDirectory(area, deadline: deadline) }
        var filesByChat: [String: Set<URL>] = [:]
        var foldersByChat: [String: Set<URL>] = [:]
        var filesByProvider: [ChatSource: Set<URL>] = [:]
        var foldersByProvider: [ChatSource: Set<URL>] = [:]
        for chat in chats {
            let files = Set(chat.historyFiles.map { $0.standardizedFileURL })
            let folders = Set(chat.historyDirectories.filter { DiskNode($0)?.directory == true }.map { $0.standardizedFileURL })
            filesByChat[chat.id] = files
            foldersByChat[chat.id] = folders
            filesByProvider[chat.source, default: []].formUnion(files)
            foldersByProvider[chat.source, default: []].formUnion(folders)
            for folder in folders { _ = measureDirectory(folder, deadline: deadline) }
        }
        let historyAreas: [ChatSource: [URL]] = [
            .codex: [locations.codex.appendingPathComponent("sessions"), locations.codex.appendingPathComponent("archived_sessions")],
            .claude: [locations.claude.appendingPathComponent("projects"), locations.claudeDesktop.appendingPathComponent("claude-code-sessions")],
        ]
        for (source, folders) in historyAreas {
            for folder in folders where DiskNode(folder)?.directory == true {
                foldersByProvider[source, default: []].insert(folder.standardizedFileURL)
                _ = measureDirectory(folder.standardizedFileURL, deadline: deadline)
            }
        }
        let indexes = (try? FileManager.default.contentsOfDirectory(at: locations.codex, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for file in indexes where (file.lastPathComponent.hasPrefix("state_") || file.lastPathComponent.hasPrefix("thread_history_"))
            && ["sqlite", "sqlite-wal", "sqlite-shm"].contains(file.pathExtension) {
            filesByProvider[.codex, default: []].insert(file.standardizedFileURL)
        }
        var result: [String: ChatDiskUsage] = [:]
        for chat in chats {
            let files = filesByChat[chat.id] ?? []
            let folders = foldersByChat[chat.id] ?? []
            let identity = identities[chat.id]
            result[chat.id] = ChatDiskUsage(
                history: files.isEmpty && folders.isEmpty ? nil : aggregate(files: files, folders: folders),
                worktree: identity, worktreeSize: identity.flatMap { sizes[$0.root] },
                sharedChats: identity.map { identity in identities.values.filter { $0.root == identity.root }.count } ?? 0
            )
        }
        let allFiles = Set(filesByProvider.values.flatMap { $0 })
        let allFolders = Set(foldersByProvider.values.flatMap { $0 })
        let chatData = aggregate(files: allFiles, folders: allFolders)
        let treeData = aggregate(files: [], folders: treeFolders, partial: incomplete)
        func providerTotal(_ source: ChatSource) -> DiskEstimate {
            let sourceRoots = (rootsByProvider[source] ?? []).union(managed.areas[source] ?? [])
            return aggregate(files: filesByProvider[source] ?? [], folders: (foldersByProvider[source] ?? []).union(sourceRoots), partial: incomplete)
        }
        sizes = sizes.filter { treeFolders.contains($0.key) || allFolders.contains($0.key) }
        inspections = inspections.filter { directories.contains($0.key) }
        return StorageSnapshot(
            chats: result, allLocal: aggregate(files: allFiles, folders: allFolders.union(treeFolders), partial: incomplete),
            worktrees: treeData, chatData: chatData, codex: providerTotal(.codex), claude: providerTotal(.claude)
        )
    }

    private func discoverManaged(_ chats: [Chat]) -> (date: Date, paths: [ChatSource: Set<String>], areas: [ChatSource: Set<URL>], partial: Bool) {
        if let managedCandidates, Date().timeIntervalSince(managedCandidates.date) < 3600 { return managedCandidates }
        var paths: [ChatSource: Set<String>] = [:]
        var areas: [ChatSource: Set<URL>] = [:]
        var partial = false
        var remaining = 2500
        let deadline = Date().addingTimeInterval(4)
        func children(_ folder: URL) -> [URL] {
            guard remaining > 0, Date() < deadline else { partial = true; return [] }
            let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            let count = min(remaining, 500)
            if urls.count > count { partial = true }
            remaining -= min(urls.count, count)
            return Array(urls.prefix(count)).filter { DiskNode($0)?.directory == true }
        }
        let codexArea = locations.codex.appendingPathComponent("worktrees")
        if DiskNode(codexArea)?.directory == true { areas[.codex, default: []].insert(codexArea.standardizedFileURL) }
        for group in children(codexArea) {
            for candidate in [group] + children(group) where FileStamp(candidate.appendingPathComponent(".git")) != nil {
                paths[.codex, default: []].insert(candidate.path)
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        var claudeAreas: Set<URL> = [locations.claude.appendingPathComponent("worktrees")]
        for chat in chats where chat.context.location == .local {
            for path in [chat.directory, chat.worktreeDirectory].compactMap({ $0 }) {
                var folder = URL(fileURLWithPath: path).standardizedFileURL
                for _ in 0..<5 {
                    if folder == home || folder.path == "/" { break }
                    claudeAreas.insert(folder.appendingPathComponent(".claude/worktrees"))
                    folder.deleteLastPathComponent()
                }
            }
        }
        for area in claudeAreas {
            if DiskNode(area)?.directory == true { areas[.claude, default: []].insert(area.standardizedFileURL) }
            for candidate in children(area) where FileStamp(candidate.appendingPathComponent(".git")) != nil {
                paths[.claude, default: []].insert(candidate.path)
            }
        }
        let result = (date: Date(), paths: paths, areas: areas, partial: partial)
        managedCandidates = result
        return result
    }

    private func aggregate(files: Set<URL>, folders: Set<URL>, partial: Bool = false) -> DiskEstimate {
        let roots = folders.filter { folder in !folders.contains { $0 != folder && WorktreeInspector.contains($0, folder) } }
        var estimates: [DiskEstimate] = []
        var incomplete = partial
        for root in roots {
            if let estimate = sizes[root] { estimates.append(estimate) }
            else { incomplete = true }
        }
        var seen: Set<DiskNode.Identity> = []
        for file in files where !roots.contains(where: { WorktreeInspector.contains($0, file) }) {
            guard let node = DiskNode(file), !node.directory else { incomplete = true; continue }
            if seen.insert(node.identity).inserted {
                estimates.append(DiskEstimate(bytes: node.bytes, partial: false, checkedAt: Date()))
            }
        }
        return DiskEstimate.total(estimates, partial: incomplete)
    }

    private func measureDirectory(_ root: URL, deadline: Date) -> DiskEstimate? {
        if let cached = sizes[root], Date().timeIntervalSince(cached.checkedAt) < 3600 { return cached }
        guard Date() < deadline, let first = DiskNode(root), first.directory else { return nil }
        var bytes = first.bytes
        var partial = false
        var seen: Set<DiskNode.Identity> = [first.identity]
        guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, _ in
            partial = true
            return true
        }) else { return nil }
        let limit = min(deadline, Date().addingTimeInterval(12))
        var entries = 0
        for case let file as URL in iterator {
            entries += 1
            guard !Task.isCancelled, entries <= 200_000, Date() < limit else { partial = true; break }
            guard let node = DiskNode(file) else { partial = true; iterator.skipDescendants(); continue }
            if node.symlink { iterator.skipDescendants() }
            if node.identity.device != first.identity.device { partial = true; iterator.skipDescendants(); continue }
            if seen.insert(node.identity).inserted { bytes = bytes &+ node.bytes }
        }
        let result = DiskEstimate(bytes: bytes, partial: partial, checkedAt: Date())
        sizes[root] = result
        return result
    }
}

private struct DiskNode {
    struct Identity: Hashable {
        let device: UInt64
        let inode: UInt64
    }
    let identity: Identity
    let directory: Bool
    let symlink: Bool
    let bytes: UInt64

    init?(_ url: URL) {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in path.map { lstat($0, &info) == 0 } ?? false }) else { return nil }
        identity = Identity(device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino))
        directory = info.st_mode & S_IFMT == S_IFDIR
        symlink = info.st_mode & S_IFMT == S_IFLNK
        bytes = UInt64(max(0, info.st_blocks)) * 512
    }
}
