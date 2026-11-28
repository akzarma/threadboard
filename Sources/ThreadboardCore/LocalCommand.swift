import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct LocalCommandResult: Sendable {
    let output: Data
    let succeeded: Bool
}

final class LocalCommand: @unchecked Sendable {
    private let process = Process()
    private let pipe = Pipe()
    private let lock = NSLock()
    private var stopped = false

    init(_ executable: String, _ arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
    }

    func run(timeout: Double = 8, limit: Int = 2 * 1024 * 1024) async -> LocalCommandResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let allowed = self.lock.withLock { !self.stopped }
                    guard allowed else { continuation.resume(returning: .init(output: Data(), succeeded: false)); return }
                    do { try self.process.run() }
                    catch { continuation.resume(returning: .init(output: Data(), succeeded: false)); return }
                    if self.lock.withLock({ self.stopped }) { self.stop() }
                    let deadline = DispatchWorkItem { self.stop() }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
                    var output = Data()
                    var complete = true
                    do {
                        while let chunk = try self.pipe.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
                            guard output.count + chunk.count <= limit else { complete = false; self.stop(); break }
                            output.append(chunk)
                        }
                    } catch { complete = false }
                    self.process.waitUntilExit()
                    deadline.cancel()
                    let succeeded = complete && !self.lock.withLock { self.stopped } && self.process.terminationStatus == 0
                    continuation.resume(returning: .init(output: output, succeeded: succeeded))
                }
            }
        } onCancel: { self.stop() }
    }

    private func stop() {
        lock.withLock { stopped = true }
        guard process.isRunning else { return }
        process.terminate()
        let process = process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}

enum LocalGit {
    static func run(at directory: URL, _ arguments: [String], timeout: Double = 8) async -> LocalCommandResult {
        await LocalCommand("/usr/bin/git", [
            "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
            "-C", directory.path,
        ] + arguments).run(timeout: timeout)
    }
}
