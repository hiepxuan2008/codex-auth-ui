import XCTest

@testable import CodexAuthBarCore

final class AccountTextTests: XCTestCase {
    private func account(
        email: String = "a@example.com", alias: String? = nil, name: String? = nil, usage: Usage? = nil
    ) -> Account {
        Account(
            accountKey: UUID().uuidString, email: email, alias: alias, accountName: name,
            plan: "business_premium", active: false, usage: usage)
    }

    func testTitlePrefersAliasAndDisambiguatesSharedEmail() {
        XCTAssertEqual(account(alias: "work").title, "work")
        let accounts = [account(name: "Acme"), account(), account(email: "b@example.com")]
        XCTAssertEqual(
            accounts.map { $0.title(among: accounts) },
            ["a@example.com (Acme)", "a@example.com (Business Premium)", "b@example.com"])
    }

    func testSubtitleShowsRemainingQuotaAndHidesStaleWindows() {
        let usage = Usage(
            primary: UsageWindow(usedPercent: 12.4, windowMinutes: 300, resetsAt: 2000),
            secondary: UsageWindow(usedPercent: 40, windowMinutes: 10080, resetsAt: 500),
            refresh: UsageRefresh(status: "http_error"))
        XCTAssertEqual(
            account(usage: usage).subtitle(now: Date(timeIntervalSince1970: 1000)),
            "Business Premium · 5h 88% left · Weekly – · update failed")
        XCTAssertEqual(account().subtitle(), "Business Premium")
    }
}

final class WeeklyResetTests: XCTestCase {
    private func text(_ minutes: Int, resetsIn seconds: Double) -> String {
        UsageWindow(usedPercent: 40, windowMinutes: minutes, resetsAt: 1000 + seconds)
            .text(now: Date(timeIntervalSince1970: 1000))
    }

    func testWeeklyWindowShowsTimeUntilReset() {
        XCTAssertEqual(text(10080, resetsIn: 3 * 86400 + 4 * 3600 + 60), "Weekly 60% left (resets in 3d 4h)")
        XCTAssertEqual(text(10080, resetsIn: 2 * 86400), "Weekly 60% left (resets in 2d)")
        XCTAssertEqual(text(10080, resetsIn: 4 * 3600 + 600), "Weekly 60% left (resets in 4h 10m)")
        XCTAssertEqual(text(10080, resetsIn: 20), "Weekly 60% left (resets in 1m)")
        XCTAssertEqual(text(300, resetsIn: 3600), "5h 60% left")
    }
}

final class ClientTests: XCTestCase {
    private func client(_ status: Int32, _ stdout: String, stderr: String = "") -> CodexAuthClient {
        CodexAuthClient { _, _ in
            CommandResult(status: status, stdout: Data(stdout.utf8), stderr: stderr)
        }
    }

    private let account = #"{"account_key":"k","email":"a@example.com","alias":null,"active":true,"future":1}"#

    func testListDecodesAndIgnoresUnknownFields() async throws {
        let accounts = try await client(0, #"{"schema_version":1,"accounts":[\#(account)]}"#).list(refresh: true)
        XCTAssertEqual(accounts.map(\.accountKey), ["k"])
        XCTAssertNil(accounts[0].usage)
    }

    func testErrorDocumentMessageIsSurfaced() async {
        let failing = client(1, #"{"schema_version":1,"error":{"code":"x","message":"no match"}}"#)
        do {
            _ = try await failing.switchTo("k")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? CodexAuthError, .failed("no match"))
        }
    }

    func testFailedDaemonRestartIsAWarning() async throws {
        let warning = try await client(1, #"{"switched_to":\#(account),"daemon":"restart_failed"}"#).switchTo("k")
        XCTAssertNotNil(warning)
    }

    func testCommandsRunOneAtATime() async throws {
        actor Gauge {
            var running = 0
            var peak = 0
            func enter() { running += 1; peak = max(peak, running) }
            func leave() { running -= 1 }
        }
        let gauge = Gauge()
        let client = CodexAuthClient { _, _ in
            await gauge.enter()
            try await Task.sleep(for: .milliseconds(20))
            await gauge.leave()
            return CommandResult(status: 0, stdout: Data(#"{"accounts":[]}"#.utf8), stderr: "")
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { _ = try await client.list(refresh: false) } }
            try await group.waitForAll()
        }
        let peak = await gauge.peak
        XCTAssertEqual(peak, 1)
    }
}

final class CommandRunnerTests: XCTestCase {
    func testCapturesOutputAndStatus() async throws {
        let result = try await CommandRunner.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], environment: [:])
        XCTAssertEqual(result.status, 3)
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "out\n")
        XCTAssertEqual(result.stderr, "err\n")
    }

    func testBackgroundChildHoldingStdoutDoesNotBlock() async throws {
        let start = Date()
        _ = try await CommandRunner.run("/bin/sh", ["-c", "/bin/sleep 5 & echo done"], environment: [:])
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testCancellationStopsInnermostChildAndLetsParentCleanUp() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        let task = Task {
            try await CommandRunner.run(
                "/bin/sh", ["-c", "/bin/sleep 30; echo cleaned > '\(marker.path)'"], environment: [:])
        }
        try await Task.sleep(for: .milliseconds(500))
        let start = Date()
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testTimeoutStopsCommand() async throws {
        let start = Date()
        let result = try await CommandRunner.run("/bin/sleep", ["30"], environment: [:], timeout: 0.3)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testShellPathIgnoresStartupNoise() {
        XCTAssertEqual(
            ToolEnvironment.parseShellPath("hi\n__PATH_BEGIN__\n/a:/b\n__PATH_END__\nbye"), "/a:/b")
        XCTAssertNil(ToolEnvironment.parseShellPath("hi"))
    }
}

@MainActor
final class ActivatorTests: XCTestCase {
    final class Log: @unchecked Sendable { var events: [String] = [] }

    final class FakeApp: DesktopApp {
        var isRunning = true
        var quitsPolitely = true
        let log: Log
        init(_ log: Log) { self.log = log }
        func quit(force: Bool) async -> Bool {
            log.events.append(force ? "force" : "quit")
            if quitsPolitely || force { isRunning = false }
            return !isRunning
        }
        func launch() async throws { log.events.append("launch"); isRunning = true }
    }

    struct FakeAccounts: AccountSwitching {
        let log: Log
        var fails = false
        func switchTo(_ accountKey: String) async throws -> String? {
            log.events.append("switch \(accountKey)")
            if fails { throw CodexAuthError.failed("nope") }
            return nil
        }
    }

    private func activate(
        _ configure: (FakeApp) -> Void = { _ in }, fails: Bool = false, stuck: StuckAppChoice = .cancel
    ) async -> (events: [String], result: Result<Bool, Error>) {
        let log = Log()
        let app = FakeApp(log)
        configure(app)
        let activator = AccountActivator(app: app, accounts: FakeAccounts(log: log, fails: fails))
        do {
            let done = try await activator.activate("k", whenStuck: { stuck }, onWarning: { _ in })
            return (log.events, .success(done))
        } catch {
            return (log.events, .failure(error))
        }
    }

    func testQuitsBeforeSwitchingThenLaunches() async {
        let run = await activate()
        XCTAssertEqual(run.events, ["quit", "switch k", "launch"])
    }

    func testClosedAppIsOpened() async {
        let run = await activate({ $0.isRunning = false })
        XCTAssertEqual(run.events, ["switch k", "launch"])
    }

    func testStuckAppLeavesAccountUntouchedWhenCancelled() async throws {
        let run = await activate({ $0.quitsPolitely = false })
        XCTAssertEqual(run.events, ["quit"])
        XCTAssertFalse(try run.result.get())
    }

    func testStuckAppCanBeForced() async {
        let run = await activate({ $0.quitsPolitely = false }, stuck: .forceQuit)
        XCTAssertEqual(run.events, ["quit", "force", "switch k", "launch"])
    }

    func testFailedSwitchReopensAppAndReportsError() async {
        let run = await activate(fails: true)
        XCTAssertEqual(run.events, ["quit", "switch k", "launch"])
        XCTAssertThrowsError(try run.result.get())
    }
}
