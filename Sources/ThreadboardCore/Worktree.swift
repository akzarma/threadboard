import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct WorktreeIdentity: Equatable, Sendable {
    public let root: URL
    let commonDirectory: URL
    let gitDirectory: URL
    let markerInode: UInt64
}

public struct WorktreeCleanupPlan: Sendable {
    public let worktree: WorktreeIdentity
    public let head: String
}

public struct StorageFailure: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

enum WorktreeInspector {
    static func inspect(_ path: String) async -> WorktreeIdentity? {
        guard path.hasPrefix("/"), !path.contains("\n"), !path.contains("\0") else { return nil }
        let directory = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let result = await LocalGit.run(at: directory, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir", "--absolute-git-dir"])
        guard result.succeeded, let text = String(data: result.output, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count == 3, lines.allSatisfy({ $0.hasPrefix("/") }) else { return nil }
        let root = URL(fileURLWithPath: lines[0]).resolvingSymlinksInPath().standardizedFileURL
        let common = URL(fileURLWithPath: lines[1]).resolvingSymlinksInPath().standardizedFileURL
        let git = URL(fileURLWithPath: lines[2]).resolvingSymlinksInPath().standardizedFileURL
        guard common != git, root.path != "/", root != FileManager.default.homeDirectoryForCurrentUser,
              root != common, root != git, !contains(root, common),
              let marker = FileStamp(root.appendingPathComponent(".git")) else { return nil }
        let list = await LocalGit.run(at: root, ["worktree", "list", "--porcelain", "-z"])
        guard list.succeeded, records(list.output).contains(where: { $0.path == root.path }) else { return nil }
        return WorktreeIdentity(root: root, commonDirectory: common, gitDirectory: git, markerInode: marker.inode)
    }

    static func contains(_ root: URL, _ candidate: URL) -> Bool {
        candidate.path == root.path || candidate.path.hasPrefix(root.path + "/")
    }

    static func references(_ chat: Chat, root: URL) -> Bool {
        guard chat.context.location == .local else { return false }
        return [chat.worktreeDirectory, chat.directory].compactMap { $0 }.contains { path in
            contains(root, URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL)
        }
    }

    static func prepare(chat: Chat, chats: [Chat]) async throws -> WorktreeCleanupPlan {
        guard chat.context.location == .local, let path = chat.worktreeDirectory ?? chat.directory,
              let identity = await inspect(path) else {
            throw StorageFailure("No verified local linked Git worktree was found. Primary checkouts and remote folders cannot be cleaned here.")
        }
        let related = chats.filter { references($0, root: identity.root) }
        guard related.count == 1, related.first?.id == chat.id else {
            throw StorageFailure("This worktree is shared by other chats. Clean it through its provider after checking those chats.")
        }
        guard chat.activity != .running, chat.activity != .checkSession else { throw ProviderActionFailure.active }
        if case .claudeCLI(_, true) = chat.destination { throw ProviderActionFailure.active }
        guard Date().timeIntervalSince(chat.updatedAt) >= 60 else {
            throw StorageFailure("Wait at least one minute after the chat’s last activity before cleaning its worktree.")
        }
        let list = await LocalGit.run(at: identity.root, ["worktree", "list", "--porcelain", "-z"])
        guard list.succeeded else { throw StorageFailure("Git couldn’t verify this worktree’s registration.") }
        let entries = records(list.output)
        guard let entry = entries.first(where: { $0.path == identity.root.path }), !entry.locked,
              !entries.contains(where: { $0.path != identity.root.path && contains(identity.root, URL(fileURLWithPath: $0.path)) }) else {
            throw StorageFailure("Locked worktrees and checkouts containing another worktree cannot be removed.")
        }
        let status = await LocalGit.run(at: identity.root, ["status", "--porcelain=v1", "--untracked-files=all"])
        guard status.succeeded, status.output.isEmpty else {
            throw StorageFailure("This worktree has uncommitted or untracked files, or Git couldn’t verify it. Save your work in the provider first.")
        }
        let head = await LocalGit.run(at: identity.root, ["rev-parse", "--verify", "HEAD"])
        let refs = await LocalGit.run(at: identity.root, ["for-each-ref", "--contains=HEAD", "--format=%(refname)", "refs/heads", "refs/remotes", "refs/tags"])
        guard head.succeeded, refs.succeeded, !refs.output.isEmpty,
              let commit = String(data: head.output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !commit.isEmpty else {
            throw StorageFailure("Save this detached work on a branch first. Cleanup won’t remove a checkout whose commits have no saved branch or tag.")
        }
        try verifyNoNestedRepositories(identity.root)
        try await verifyNotInUse(identity.root)
        return WorktreeCleanupPlan(worktree: identity, head: commit)
    }

    static func remove(_ plan: WorktreeCleanupPlan, chat: Chat, chats: [Chat]) async throws {
        let current = try await prepare(chat: chat, chats: chats)
        guard current.worktree == plan.worktree, current.head == plan.head else {
            throw StorageFailure("The worktree changed after confirmation. Review it again before cleaning.")
        }
        let result = await LocalCommand("/usr/bin/git", [
            "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
            "--git-dir", current.worktree.commonDirectory.path, "worktree", "remove", "--", current.worktree.root.path,
        ]).run(timeout: 60)
        guard result.succeeded else {
            throw StorageFailure("Git didn’t confirm removal. It may have refused a dirty, locked, or changed checkout. Check the worktree before retrying; no force-removal was attempted.")
        }
    }

    private static func verifyNoNestedRepositories(_ root: URL) throws {
        var readable = true
        guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], errorHandler: { _, _ in
            readable = false
            return false
        }) else { throw StorageFailure("The worktree couldn’t be inspected safely.") }
        let started = Date()
        var entries = 0
        for case let url as URL in iterator {
            entries += 1
            if Task.isCancelled { throw CancellationError() }
            guard entries <= 300_000, Date().timeIntervalSince(started) < 20 else {
                throw StorageFailure("This checkout is too large to inspect safely here. Use the provider’s worktree cleanup instead.")
            }
            if url == root.appendingPathComponent(".git") { iterator.skipDescendants(); continue }
            if url.lastPathComponent == ".git" {
                throw StorageFailure("This worktree contains a submodule or embedded repository. Clean it through its provider or Git.")
            }
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { iterator.skipDescendants() }
        }
        guard readable else { throw StorageFailure("Some worktree files couldn’t be inspected. Cleanup was refused.") }
    }

    private static func verifyNotInUse(_ root: URL) async throws {
        #if os(macOS)
        let result = await LocalCommand("/usr/sbin/lsof", ["-a", "-d", "cwd", "-u", String(getuid()), "-Fpn0"]).run(timeout: 12)
        guard result.succeeded, let output = String(data: result.output, encoding: .utf8) else {
            throw StorageFailure("Running processes couldn’t be checked safely. Close the chat’s terminals and clean through its provider.")
        }
        for field in output.split(separator: "\0") {
            let value = field.trimmingCharacters(in: .newlines)
            if value.hasPrefix("n"), contains(root, URL(fileURLWithPath: String(value.dropFirst())).resolvingSymlinksInPath().standardizedFileURL) {
                throw StorageFailure("A process still has this worktree open as its working directory. Close its terminal or session first.")
            }
        }
        #else
        throw StorageFailure("Worktree cleanup is only available in the Mac app.")
        #endif
    }

    private struct Entry {
        let path: String
        let locked: Bool
    }

    private static func records(_ data: Data) -> [Entry] {
        guard let output = String(data: data, encoding: .utf8) else { return [] }
        var entries: [Entry] = []
        var path: String?
        var locked = false
        for field in output.split(separator: "\0", omittingEmptySubsequences: false) {
            if field.hasPrefix("worktree ") {
                if let path { entries.append(Entry(path: path, locked: locked)) }
                path = URL(fileURLWithPath: String(field.dropFirst(9))).resolvingSymlinksInPath().standardizedFileURL.path
                locked = false
            } else if field == "locked" || field.hasPrefix("locked ") { locked = true }
        }
        if let path { entries.append(Entry(path: path, locked: locked)) }
        return entries
    }
}
