import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public actor UsageReader {
    public init() {}

    public func read(_ source: ChatSource) async -> ProviderUsage {
        guard !Task.isCancelled, let executable = ProviderCLI.executable(for: source) else { return .unavailable(source) }
        let query = ProviderRPC(executable: executable, source: source)
        guard let data = await query.read(), !Task.isCancelled, let result = object(data) else { return .unavailable(source) }
        return source == .codex ? .codex(result) : .claude(result)
    }

}

enum ProviderCLI {
    static func executable(for source: ChatSource) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates: [URL] = []
        if source == .codex {
            for folder in [home.appendingPathComponent("Applications"), URL(fileURLWithPath: "/Applications")] {
                for path in ["Codex.app/Contents/Resources/codex", "ChatGPT.app/Contents/Resources/codex-cli/bin/codex"] {
                    candidates.append(folder.appendingPathComponent(path))
                }
            }
        }
        let name = source == .codex ? "codex" : "claude"
        let paths = [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        candidates += paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
        let versions = (try? FileManager.default.contentsOfDirectory(
            at: home.appendingPathComponent(".nvm/versions/node"), includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )) ?? []
        candidates += versions.sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
            .map { $0.appendingPathComponent("bin/\(name)") }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

enum CodexRequest: Sendable {
    case usage
    case chat(ProviderChatAction, UUID)
}

final class ProviderRPC: @unchecked Sendable {
    private let source: ChatSource
    private let request: CodexRequest
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let queue = DispatchQueue(label: "Threadboard.usage-query")
    private var continuation: CheckedContinuation<Data?, Never>?
    private var buffer = Data()
    private var initialized = false
    private var finished = false
    private var timeout: DispatchWorkItem?

    init(executable: URL, source: ChatSource, request: CodexRequest = .usage) {
        self.source = source
        self.request = request
        process.executableURL = executable
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = executable.deletingLastPathComponent().path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        if source == .codex {
            process.arguments = ["app-server", "--stdio", "-c", "analytics.enabled=false"]
        } else {
            process.arguments = [
                "--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                "--safe-mode", "--no-session-persistence", "--no-chrome", "--tools", "",
                "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--permission-prompts", "none",
            ]
            environment.removeValue(forKey: "CLAUDECODE")
            environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        }
        process.environment = environment
    }

    func read() async -> Data? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { self.start(continuation) }
            }
        } onCancel: {
            self.queue.async { self.finish(nil) }
        }
    }

    private func start(_ continuation: CheckedContinuation<Data?, Never>) {
        guard !finished else { continuation.resume(returning: nil); return }
        self.continuation = continuation
        #if canImport(Darwin)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { [weak self] in self?.receive(data) }
        }
        do { try process.run() }
        catch { finish(nil); return }
        let deadline = DispatchWorkItem { [weak self] in self?.finish(nil) }
        timeout = deadline
        let seconds: Double
        if case .chat = request { seconds = 60 } else { seconds = 20 }
        queue.asyncAfter(deadline: .now() + seconds, execute: deadline)
        if source == .codex {
            let name: String
            if case .chat = request { name = "threadboard_management" } else { name = "threadboard_usage" }
            send([
                "id": 1, "method": "initialize",
                "params": ["clientInfo": ["name": name, "version": "0.1.0"], "capabilities": ["experimentalApi": true]],
            ])
        } else {
            send([
                "type": "control_request", "request_id": "threadboard-init",
                "request": ["subtype": "initialize", "hooks": [:], "sdkMcpServers": []],
            ])
        }
    }

    private func receive(_ data: Data) {
        guard !finished else { return }
        guard !data.isEmpty, buffer.count + data.count <= 1024 * 1024 else { finish(nil); return }
        buffer.append(data)
        while !finished, let newline = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<newline])
            buffer.removeSubrange(...newline)
            guard let row = object(line) else { continue }
            if source == .codex { receiveCodex(row) }
            else { receiveClaude(row) }
        }
    }

    private func receiveCodex(_ row: Record) {
        guard let id = row["id"] as? Int, (1...3).contains(id) else { return }
        guard row["error"] == nil, let result = row["result"] as? Record else { finish(nil); return }
        if id == 1, !initialized {
            initialized = true
            send(["method": "initialized"])
            switch request {
            case .usage:
                send(["id": 2, "method": "account/rateLimits/read"])
            case .chat(_, let session):
                send(["id": 2, "method": "thread/read", "params": ["threadId": session.uuidString.lowercased(), "includeTurns": false]])
            }
        } else if id == 2, initialized {
            switch request {
            case .usage:
                finish(try? JSONSerialization.data(withJSONObject: result))
            case .chat(let action, let session):
                guard let thread = result["thread"] as? Record,
                      (thread["id"] as? String)?.lowercased() == session.uuidString.lowercased(),
                      let status = thread["status"] as? Record,
                      let type = status["type"] as? String, ["idle", "notLoaded"].contains(type) else { finish(nil); return }
                send(["id": 3, "method": action.method, "params": ["threadId": session.uuidString.lowercased()]])
            }
        } else if id == 3, initialized, case .chat = request {
            finish(try? JSONSerialization.data(withJSONObject: result))
        }
    }

    private func receiveClaude(_ row: Record) {
        if row["type"] as? String == "control_request" { finish(nil); return }
        guard row["type"] as? String == "control_response", let response = row["response"] as? Record,
              let id = response["request_id"] as? String,
              id == "threadboard-init" || id == "threadboard-usage" else { return }
        guard response["subtype"] as? String == "success", let result = response["response"] as? Record else { finish(nil); return }
        if id == "threadboard-init", !initialized {
            initialized = true
            send([
                "type": "control_request", "request_id": "threadboard-usage",
                "request": ["subtype": "get_usage", "skip_behaviors": true],
            ])
        } else if id == "threadboard-usage", initialized {
            finish(try? JSONSerialization.data(withJSONObject: result))
        }
    }

    private func send(_ row: Record) {
        guard !finished, let data = try? JSONSerialization.data(withJSONObject: row) else { finish(nil); return }
        do { try input.fileHandleForWriting.write(contentsOf: data + Data([10])) }
        catch { finish(nil) }
    }

    private func finish(_ data: Data?) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        timeout = nil
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        buffer.removeAll()
        if process.isRunning {
            process.terminate()
            let process = process
            queue.asyncAfter(deadline: .now() + 1) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(returning: data)
    }
}
