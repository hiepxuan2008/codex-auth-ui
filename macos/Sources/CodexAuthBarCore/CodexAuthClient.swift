import Foundation

public enum CodexAuthError: LocalizedError, Equatable {
    case notInstalled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "codex-auth was not found. Install it with: npm install -g @loongphy/codex-auth"
        case .failed(let message):
            return message
        }
    }
}

public protocol AccountSwitching: Sendable {
    /// Returns a warning when the switch succeeded with a caveat.
    func switchTo(_ accountKey: String) async throws -> String?
}

/// Runs codex-auth commands one at a time, as docs/json-api.md requires.
public actor CodexAuthClient: AccountSwitching {
    public typealias Run = @Sendable ([String], TimeInterval?) async throws -> CommandResult

    private let run: Run
    private var tail: Task<Void, Never>?

    public init(run: @escaping Run) {
        self.run = run
    }

    public init(bundledCodex: String?) {
        let environment = Task { await ToolEnvironment.resolve(bundledCodex: bundledCodex) }
        self.init { arguments, timeout in
            let environment = await environment.value
            guard let tool = ToolEnvironment.find("codex-auth", in: environment) else {
                throw CodexAuthError.notInstalled
            }
            return try await CommandRunner.run(
                tool, arguments, environment: environment, timeout: timeout)
        }
    }

    /// `refresh: false` reads stored data only and makes no network request.
    public func list(refresh: Bool) async throws -> [Account] {
        let result = try await execute(["list", refresh ? "--api" : "--skip-api", "--json"], timeout: 90)
        return try decode(ListDocument.self, result).accounts
    }

    public func switchTo(_ accountKey: String) async throws -> String? {
        let result = try await execute(["switch", accountKey, "--json"], timeout: 90)
        // A failed daemon restart exits with 1 although the account changed.
        let document = try decode(SwitchDocument.self, result)
        return document.daemon == "restart_failed"
            ? "The account was switched, but the Codex background service did not restart." : nil
    }

    /// Returns the account that is active after the removal.
    public func remove(_ accountKey: String) async throws -> String? {
        let result = try await execute(["remove", accountKey, "--json"], timeout: 60)
        return try decode(RemoveDocument.self, result).newActiveAccountKey
    }

    public func login() async throws {
        let result = try await execute(["login"], timeout: nil)
        guard result.status == 0 else { throw failure(result) }
    }

    private func execute(_ arguments: [String], timeout: TimeInterval?) async throws -> CommandResult {
        let previous = tail
        let run = run
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await run(arguments, timeout)
        }
        tail = Task { _ = await task.result }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ result: CommandResult) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let document = try? decoder.decode(type, from: result.stdout) else {
            throw failure(result)
        }
        return document
    }

    private func failure(_ result: CommandResult) -> CodexAuthError {
        if let document = try? JSONDecoder().decode(ErrorDocument.self, from: result.stdout) {
            return .failed(document.error.message)
        }
        let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(500)
        return .failed(detail.isEmpty ? "codex-auth exited with status \(result.status)." : String(detail))
    }
}
