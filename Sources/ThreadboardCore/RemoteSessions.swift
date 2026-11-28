import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct RemoteCodexSource: Codable, Sendable {
    public let hostId: String
    public let sshAlias: String
    public let hostName: String?
    public let hostKeyAlias: String?
    public let readerPath: String
    public let label: String
    public let surface: SessionSurface
    public let location: SessionLocation

    var valid: Bool {
        !hostId.isEmpty && hostId.utf8.count <= 256 && !hostId.contains("\n") && !hostId.contains("\0")
            && sshAlias.range(of: "^[A-Za-z0-9][A-Za-z0-9._@-]{0,200}$", options: .regularExpression) != nil
            && (hostName.map { $0.range(of: "^[A-Za-z0-9][A-Za-z0-9.:-]{0,252}$", options: .regularExpression) != nil } ?? true)
            && (hostKeyAlias.map { $0.range(of: "^[A-Za-z0-9][A-Za-z0-9._@:-]{0,252}$", options: .regularExpression) != nil } ?? true)
            && readerPath.hasPrefix("/") && readerPath.utf8.count < 4096 && !readerPath.contains("\0") && !readerPath.contains("\n")
            && !label.isEmpty && label.count <= 80 && [.ssh, .remote].contains(location)
    }
}

public struct RemoteSessionUpdate: Sendable {
    public let hostId: String
    public let chats: [Chat]?
    public let partial: Bool
    public let problem: String?
}

public struct RemoteSessionReader: Sendable {
    public init() {}

    public func updates() -> AsyncStream<RemoteSessionUpdate> {
        AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            let file = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Threadboard/remote-sources.json")
            guard FileManager.default.fileExists(atPath: file.path) else { continuation.finish(); return }
            guard let stamp = FileStamp(file), stamp.size <= 256 * 1024,
                  let data = try? Data(contentsOf: file), let sources = try? JSONDecoder().decode([RemoteCodexSource].self, from: data),
                  sources.count <= 12, sources.allSatisfy(\.valid), Set(sources.map(\.hostId)).count == sources.count else {
                continuation.yield(RemoteSessionUpdate(hostId: "configuration", chats: nil, partial: true, problem: "Remote-source configuration couldn’t be read. Local chats remain available."))
                continuation.finish()
                return
            }
            let connections = sources.map { RemoteConnection(source: $0, continuation: continuation) }
            continuation.onTermination = { _ in for connection in connections { connection.stop() } }
            for connection in connections { connection.start() }
            if connections.isEmpty { continuation.finish() }
        }
    }
}

private struct RemoteEnvelope: Decodable {
    let version: Int
    let partial: Bool
    let chats: [RemoteChat]
}

private struct RemoteChat: Decodable {
    let id: UUID
    let title: String
    let cwd: String?
    let updatedAt: Double
    let activity: String
    let revision: String
    let archived: Bool

    func chat(source: RemoteCodexSource) -> Chat? {
        guard updatedAt.isFinite, updatedAt >= 0, let activity = Activity(rawValue: activity), revision.utf8.count <= 512 else { return nil }
        return Chat(
            source: .codex, session: id, title: String(title.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160)),
            directory: cwd, updatedAt: Date(timeIntervalSince1970: updatedAt), activity: activity, revision: revision,
            archived: archived, destination: .codexRemote(thread: id, hostId: source.hostId), conversation: "",
            context: SessionContext(surface: source.surface, location: source.location), hostId: source.hostId
        )
    }
}

private final class RemoteConnection: @unchecked Sendable {
    private let source: RemoteCodexSource
    private let continuation: AsyncStream<RemoteSessionUpdate>.Continuation
    private let queue = DispatchQueue(label: "Threadboard.remote-codex", qos: .utility)
    private var process: Process?
    private var pipe: Pipe?
    private var pending = Data()
    private var generation = 0
    private var stopped = false
    private var retryDelay: Double = 3
    private var retry: DispatchWorkItem?
    private var watchdog: DispatchWorkItem?

    init(source: RemoteCodexSource, continuation: AsyncStream<RemoteSessionUpdate>.Continuation) {
        self.source = source
        self.continuation = continuation
    }

    func start() { queue.async { self.connect() } }

    func stop() {
        queue.async {
            self.stopped = true
            self.retry?.cancel()
            self.watchdog?.cancel()
            self.disconnect()
        }
    }

    private func connect() {
        guard !stopped else { return }
        generation += 1
        let generation = generation
        let process = Process()
        let output = Pipe()
        pending.removeAll(keepingCapacity: true)
        self.process = process
        pipe = output
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        let quoted = "'" + source.readerPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        var arguments = [
            "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2",
        ]
        if let hostName = source.hostName { arguments += ["-o", "HostName=" + hostName] }
        if let hostKeyAlias = source.hostKeyAlias { arguments += ["-o", "HostKeyAlias=" + hostKeyAlias] }
        process.arguments = arguments + ["--", source.sshAlias, "exec python3 " + quoted + " --watch"]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { [weak self] in self?.receive(data, generation: generation) }
        }
        process.terminationHandler = { [weak self] _ in
            self?.queue.async { [weak self] in self?.failed(generation: generation) }
        }
        emit(chats: nil, partial: false, problem: "Connecting to \(source.label)…")
        do { try process.run() }
        catch { failed(generation: generation); return }
        armWatchdog(generation: generation, seconds: 20)
    }

    private func receive(_ data: Data, generation: Int) {
        guard !stopped, generation == self.generation else { return }
        guard !data.isEmpty, pending.count + data.count <= 8 * 1024 * 1024 else { failed(generation: generation); return }
        pending.append(data)
        while let newline = pending.firstIndex(of: 10) {
            let line = Data(pending[..<newline])
            pending.removeSubrange(...newline)
            guard let envelope = try? JSONDecoder().decode(RemoteEnvelope.self, from: line), envelope.version == 1,
                  envelope.chats.count <= 30_000 else { continue }
            var seen: Set<String> = []
            let chats = envelope.chats.compactMap { $0.chat(source: source) }.filter { seen.insert($0.id).inserted }
            retryDelay = 3
            armWatchdog(generation: generation, seconds: 25)
            emit(chats: chats, partial: envelope.partial,
                 problem: envelope.partial ? "Some \(source.label) metadata is unreadable; keeping previously discovered cards." : nil)
        }
    }

    private func failed(generation: Int) {
        guard !stopped, generation == self.generation else { return }
        self.generation += 1
        watchdog?.cancel()
        disconnect()
        emit(chats: nil, partial: true, problem: "\(source.label) is disconnected; remote statuses may be stale. Retrying trusted SSH—check its connection and reader installation.")
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retry = work
        queue.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(30, retryDelay * 2)
    }

    private func armWatchdog(generation: Int, seconds: Double) {
        watchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.failed(generation: generation) }
        watchdog = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func emit(chats: [Chat]?, partial: Bool, problem: String?) {
        continuation.yield(RemoteSessionUpdate(hostId: source.hostId, chats: chats, partial: partial, problem: problem))
    }

    private func disconnect() {
        pipe?.fileHandleForReading.readabilityHandler = nil
        process?.terminationHandler = nil
        if let process, process.isRunning {
            process.terminate()
            queue.asyncAfter(deadline: .now() + 1) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        process = nil
        pipe = nil
        pending.removeAll()
    }
}
