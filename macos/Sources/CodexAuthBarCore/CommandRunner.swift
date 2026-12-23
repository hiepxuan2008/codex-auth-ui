import Darwin
import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: String

    public init(status: Int32, stdout: Data, stderr: String) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CommandRunner {
    /// Runs a command to completion. Cancelling the surrounding task stops it.
    ///
    /// Output goes through temporary files rather than pipes: `switch` may
    /// restart a daemon that inherits stdout, and a pipe would never reach EOF.
    public static func run(
        _ executable: String, _ arguments: [String], environment: [String: String],
        timeout: TimeInterval? = nil
    ) async throws -> CommandResult {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-auth-bar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let outURL = directory.appendingPathComponent("out")
        let errURL = directory.appendingPathComponent("err")
        try Data().write(to: outURL)
        try Data().write(to: errURL)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = try FileHandle(forWritingTo: outURL)
        process.standardError = try FileHandle(forWritingTo: errURL)

        let exited = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in exited.continuation.finish() }
        try Task.checkCancellation()
        try process.run()

        let pid = process.processIdentifier
        let watchdog = timeout.map { seconds in
            Task.detached {
                try await Task.sleep(for: .seconds(seconds))
                await stopTree(pid) { process.isRunning }
            }
        }
        await withTaskCancellationHandler {
            // The stream itself ends early on cancellation, so wait in a task
            // that is not cancelled and always observe the real exit.
            await Task.detached { for await _ in exited.stream {} }.value
        } onCancel: {
            Task.detached { await stopTree(pid) { process.isRunning } }
        }
        watchdog?.cancel()
        try Task.checkCancellation()

        return CommandResult(
            status: process.terminationStatus,
            stdout: try Data(contentsOf: outURL),
            stderr: String(decoding: try Data(contentsOf: errURL), as: UTF8.self))
    }

    /// Stops the innermost children first, so the CLI sees `codex login` fail
    /// and removes its scratch directory; kills whatever is left after that.
    private static func stopTree(_ pid: pid_t, isRunning: () -> Bool) async {
        guard isRunning() else { return }
        for leaf in descendants(of: pid).filter({ children(of: $0).isEmpty }) {
            kill(leaf, SIGTERM)
        }
        for _ in 0..<30 {
            guard isRunning() else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard isRunning() else { return }
        for process in descendants(of: pid) { kill(process, SIGKILL) }
    }

    private static func descendants(of pid: pid_t) -> [pid_t] {
        [pid] + children(of: pid).flatMap(descendants)
    }

    private static func children(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(pid, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
        return count > 0 ? Array(buffer.prefix(Int(count))) : []
    }
}
