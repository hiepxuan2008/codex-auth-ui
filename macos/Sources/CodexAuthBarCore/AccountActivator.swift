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

public protocol SignInApp: DesktopApp {
    func waitForSignIn() async throws
}

@MainActor
public final class AccountActivator {
    private let primary: SignInApp
    private let companion: DesktopApp?
    private let restartHelper: () async throws -> Void
    private var apps: [DesktopApp] { [companion, primary].compactMap { $0 } }
    private let accounts: AccountSwitching

    public init(app: SignInApp, companion: DesktopApp?, accounts: AccountSwitching,
                restartHelper: @escaping () async throws -> Void) {
        self.primary = app
        self.companion = companion
        self.restartHelper = restartHelper
        self.accounts = accounts
    }

    public var isRunning: Bool { apps.contains { $0.isRunning } }
    public var appNames: String { apps.reversed().map(\.name).joined(separator: " and ") }

    private func restore(_ previouslyRunning: [DesktopApp]) async {
        for app in previouslyRunning.reversed() where !app.isRunning { try? await app.launch() }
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

        do {
            try await primary.launch()
        } catch {
            throw CodexAuthError.failed("The account switched, but ChatGPT could not open. \(error.localizedDescription)")
        }
        if let companion {
            do {
                try await primary.waitForSignIn()
                try await restartHelper()
                try await companion.launch()
            } catch {
                onWarning("Could not restart Skydive. \(error.localizedDescription)")
            }
        }
        if let warning { onWarning(warning) }
        return true
    }
}
