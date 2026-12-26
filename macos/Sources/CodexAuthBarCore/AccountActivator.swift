import Foundation

@MainActor
public protocol DesktopApp: AnyObject {
    var name: String { get }
    var isRunning: Bool { get }
    /// Returns false when the app is still running after a reasonable wait.
    func quit(force: Bool) async -> Bool
    func launch() async throws
}

public enum StuckAppChoice: Sendable {
    case wait, forceQuit, cancel
}

/// Opens the primary app last so it has focus for task resumption.
@MainActor
public final class AccountActivator {
    private let apps: [DesktopApp]
    private let accounts: AccountSwitching

    public init(app: DesktopApp, companion: DesktopApp? = nil, accounts: AccountSwitching) {
        self.apps = [companion, app].compactMap { $0 }
        self.accounts = accounts
    }

    public var isRunning: Bool { apps.contains { $0.isRunning } }
    public var appNames: String { apps.reversed().map(\.name).joined(separator: " and ") }

    private func restore(_ previouslyRunning: [DesktopApp]) async {
        for app in previouslyRunning where !app.isRunning { try? await app.launch() }
    }

    /// Returns false if the user gave up while the app refused to quit, in
    /// which case the account is unchanged.
    ///
    /// The app must be gone before the switch: it can write refreshed tokens
    /// for the old account to auth.json while it is still alive.
    public func activate(
        _ accountKey: String,
        whenStuck: (String) -> StuckAppChoice,
        onWarning: (String) -> Void
    ) async throws -> Bool {
        let previouslyRunning = apps.filter { $0.isRunning }
        while let app = apps.first(where: { $0.isRunning }) {
            var force = false
            while app.isRunning {
                if await app.quit(force: force) { break }
                switch whenStuck(app.name) {
                case .wait: force = false
                case .forceQuit: force = true
                case .cancel:
                    await restore(previouslyRunning)
                    return false
                }
            }
        }

        let warning: String?
        do {
            warning = try await accounts.switchTo(accountKey)
        } catch {
            await restore(previouslyRunning)
            throw error
        }

        var failures: [String] = []
        for app in apps {
            do { try await app.launch() }
            catch { failures.append("\(app.name): \(error.localizedDescription)") }
        }
        if let warning { onWarning(warning) }
        if !failures.isEmpty {
            throw CodexAuthError.failed("The account switched, but launch failed.\n" + failures.joined(separator: "\n"))
        }
        return true
    }
}
