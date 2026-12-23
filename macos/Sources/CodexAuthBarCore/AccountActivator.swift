import Foundation

@MainActor
public protocol DesktopApp: AnyObject {
    var isRunning: Bool { get }
    /// Returns false when the app is still running after a reasonable wait.
    func quit(force: Bool) async -> Bool
    func launch() async throws
}

public enum StuckAppChoice: Sendable {
    case wait, forceQuit, cancel
}

/// Quits the app, switches the account, then opens the app again.
@MainActor
public final class AccountActivator {
    private let app: DesktopApp
    private let accounts: AccountSwitching

    public init(app: DesktopApp, accounts: AccountSwitching) {
        self.app = app
        self.accounts = accounts
    }

    /// Returns false if the user gave up while the app refused to quit, in
    /// which case the account is unchanged.
    ///
    /// The app must be gone before the switch: it can write refreshed tokens
    /// for the old account to auth.json while it is still alive.
    public func activate(
        _ accountKey: String,
        whenStuck: () -> StuckAppChoice,
        onWarning: (String) -> Void
    ) async throws -> Bool {
        let wasRunning = app.isRunning
        var force = false
        while app.isRunning {
            if await app.quit(force: force) { break }
            switch whenStuck() {
            case .wait: force = false
            case .forceQuit: force = true
            case .cancel: return false
            }
        }

        let warning: String?
        do {
            warning = try await accounts.switchTo(accountKey)
        } catch {
            if wasRunning { try? await app.launch() }
            throw error
        }
        try await app.launch()
        if let warning { onWarning(warning) }
        return true
    }
}
