import XCTest

@testable import CodexAuthBarCore

final class AccountTextTests: XCTestCase {
    private func account(
        email: String = "a@example.com", alias: String? = nil, name: String? = nil, usage: Usage? = nil,
        expires: Double? = nil
    ) -> Account {
        Account(
            accountKey: UUID().uuidString, email: email, alias: alias, accountName: name,
            plan: "business_premium", planExpiresAt: expires, active: false, usage: usage)
    }

    func testTitlePrefersAliasAndDisambiguatesSharedEmail() {
        XCTAssertEqual(account(alias: "work").title, "work")
        let accounts = [account(name: "Acme"), account(), account(email: "b@example.com")]
        XCTAssertEqual(
            accounts.map { $0.title(among: accounts) },
            ["a@example.com (Acme)", "a@example.com (Business Premium)", "b@example.com"])
    }

    func testDetailShowsPlanAndWorkspace() {
        XCTAssertEqual(account(name: "Acme").detail, "Business Premium · Acme")
        XCTAssertEqual(account().detail, "Business Premium")
    }

    func testBillingDate() throws {
        // 9 January 2027, 17:15 UTC
        let expires = 1_799_514_900.0
        func billing(_ secondsBefore: Double) -> BillingDate? {
            BillingDate(account(expires: expires), now: Date(timeIntervalSince1970: expires - secondsBefore))
        }
        let (locale, utc) = (Locale(identifier: "en_GB"), TimeZone(identifier: "UTC")!)
        let date = try XCTUnwrap(billing(15 * 86400 + 60))
        XCTAssertEqual(date.day(locale: locale, timeZone: utc), "9 Jan")
        XCTAssertEqual(date.countdown, "in 15d")
        XCTAssertEqual(date.description(locale: locale, timeZone: utc), "Sat, 9 Jan 2027 (in 15d), unless cancelled")
        XCTAssertEqual(billing(3600)?.countdown, "in <1d")
        XCTAssertNil(billing(-1))
        XCTAssertNil(BillingDate(account()))
    }

    func testLimitsAreFoundByWindowLength() {
        let usage = Usage(
            primary: UsageWindow(usedPercent: 40, windowMinutes: 10080, resetsAt: 1000 + 3 * 86400 + 4 * 3600),
            secondary: nil, refresh: UsageRefresh(status: "http_error"))
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(
            account(usage: usage).limit(minutes: 10080, now: now), 
            UsageCell(
                percentLeft: 60, detail: "3d 4h", resetsAt: now + 3 * 86400 + 4 * 3600))
        XCTAssertEqual(account(usage: usage).limit(minutes: 300, now: now), .unknown)
        XCTAssertTrue(account(usage: usage).usageUpdateFailed)
        XCTAssertFalse(account().usageUpdateFailed)
    }
}

final class UsageCellTests: XCTestCase {
    private func cell(used: Double, resetsIn seconds: Double = 60) -> UsageCell {
        UsageWindow(usedPercent: used, windowMinutes: 300, resetsAt: 1000 + seconds)
            .cell(now: Date(timeIntervalSince1970: 1000))
    }

    func testCountdown() {
        XCTAssertEqual(countdown(2 * 86400), "2d")
        XCTAssertEqual(countdown(3 * 86400 + 4 * 3600 + 60), "3d 4h")
        XCTAssertEqual(cell(used: 0, resetsIn: 4 * 3600 + 600).detail, "4h 10m")
        XCTAssertEqual(cell(used: 0, resetsIn: 20).detail, "1m")
        XCTAssertEqual(cell(used: 0, resetsIn: 5 * 3600 + 30).detail, "5h")
    }

    func testDescriptionHasExactResetDate() {
        func text(_ cell: UsageCell) -> String {
            cell.description(locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!)
        }
        // 28 December 2026, 11:10 UTC
        let reset = Date(timeIntervalSince1970: 1_798_456_200)
        XCTAssertEqual(
            text(UsageCell(percentLeft: 40, detail: "4d 17h", resetsAt: reset)),
            "40% left, resets Mon 28 Dec at 11:10 (in 4d 17h)")
        XCTAssertEqual(text(UsageCell(percentLeft: 100, detail: "not started")), "100% left, not started")
        XCTAssertEqual(text(.unknown), "not available")
    }

    func testStaleWindowHidesItsPercentage() {
        XCTAssertEqual(cell(used: 40, resetsIn: -1), .unknown)
        XCTAssertEqual(UsageCell.unknown.percentText, "–")
        XCTAssertFalse(UsageCell.unknown.isLow)
    }

    func testLowMatchesTheDisplayedNumber() {
        XCTAssertEqual([90, 90.4, 91, 100].map { cell(used: $0).percentText }, ["10%", "10%", "9%", "0%"])
        XCTAssertEqual([90, 90.4, 91, 100].map { cell(used: $0).isLow }, [false, false, true, true])
    }
}

final class SkydiveTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1000)

    private func body(used: Int, resetsIn: Int, trial: Bool = true, willReset: Bool = true) -> Data {
        Data(#"{"rate_limit":{"primary_window":{"used_percent":\#(used),"limit_window_seconds":604800,"reset_at":\#(1000 + resetsIn),"is_trial":\#(trial),"will_reset":\#(willReset)}}}"#.utf8)
    }

    private func cell(_ body: Data, at date: Date? = nil) -> UsageCell? {
        SkydiveUsage.parse(body, now: now)?.cell(now: date ?? now)
    }

    func testCell() {
        let unstarted = UsageCell(percentLeft: 100, detail: "not started")
        XCTAssertEqual(
            cell(body(used: 67, resetsIn: 4 * 86400 + 3600)), 
            UsageCell(percentLeft: 33, detail: "4d 1h", resetsAt: now + 4 * 86400 + 3600))
        XCTAssertEqual(cell(body(used: 0, resetsIn: 604800)), unstarted)
        XCTAssertEqual(cell(body(used: 0, resetsIn: 604800), at: now + 3600), unstarted)
        XCTAssertEqual(
            cell(body(used: 40, resetsIn: 3600, willReset: false)), UsageCell(percentLeft: 60, detail: "no reset"))
        XCTAssertEqual(cell(body(used: 40, resetsIn: 3600), at: now + 7200), .unknown)
        XCTAssertNil(cell(body(used: 40, resetsIn: 3600, trial: false)))
        XCTAssertNil(cell(Data("{}".utf8)))
    }

    func testEndpointOverrideOnlyAcceptsThisMachine() {
        func host(_ url: String) -> String? {
            SkydiveClient.endpoint(["CODEX_AUTH_BAR_SKYDIVE_URL": url]).host
        }
        XCTAssertEqual(host("http://127.0.0.1:9/usage"), "127.0.0.1")
        XCTAssertEqual(host("https://evil.example/usage"), "chatgpt.com")
        XCTAssertEqual(host("https://127.0.0.1.evil.example/usage"), "chatgpt.com")
        XCTAssertEqual(host("https://localhost@evil.example/usage"), "chatgpt.com")
    }

    func testEachAccountIsQueriedWithItsOwnCredentials() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("accounts"), withIntermediateDirectories: true)
        // base64url of "user::a" and "user::b"
        for (name, id) in [("dXNlcjo6YQ", "a"), ("dXNlcjo6Yg", "b")] {
            try Data(#"{"tokens":{"access_token":"token-\#(id)","account_id":"\#(id)"}}"#.utf8)
                .write(to: home.appendingPathComponent("accounts/\(name).auth.json"))
        }
        let accounts = ["user::a", "user::b", "user::missing"].map {
            Account(accountKey: $0, email: "", alias: nil, accountName: nil, plan: nil, planExpiresAt: nil, active: false, usage: nil)
        }
        let good = body(used: 10, resetsIn: 3600)
        let client = SkydiveClient(environment: ["CODEX_HOME": home.path]) { request in
            let id = request.value(forHTTPHeaderField: "ChatGPT-Account-Id") ?? ""
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-\(id)")
            let status = id == "a" ? 200 : 401
            return (good, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        let usage = await client.usage(for: accounts)
        XCTAssertEqual(Array(usage.keys), ["user::a"])
    }
}

final class AutoSwitchTests: XCTestCase {
    private let meta = #"{"type":"session_meta","payload":{"originator":"Codex Desktop","thread_source":"user"}}"#
    private let stopped = #"{"timestamp":"2026-12-25T00:40:54.136Z","type":"event_msg","payload":{"type":"task_complete","error":{"message":"x","codex_error_info":"usage_limit_exceeded"}}}"#

    private func stop(_ lines: String..., meta: String? = nil) -> Date? {
        QuotaStop.stopDate(head: Data(((meta ?? self.meta) + "\n").utf8), tail: Data(lines.joined(separator: "\n").utf8))
    }

    func testDetectsQuotaStop() {
        let later = #"{"timestamp":"2026-12-25T00:41:00.000Z","type":"event_msg","payload":{"type":"item_completed"}}"#
        let date = stop("partial line}", stopped, later)
        XCTAssertEqual(date?.timeIntervalSince1970 ?? 0, 1_798_159_254.136, accuracy: 0.01)
    }

    func testIgnoresResumedFinishedAndForeignTasks() {
        let started = #"{"timestamp":"2026-12-25T00:44:05.640Z","type":"event_msg","payload":{"type":"task_started"}}"#
        let done = #"{"timestamp":"2026-12-25T00:45:05.640Z","type":"event_msg","payload":{"type":"task_complete"}}"#
        // The words alone, for example inside a message, are not a stop.
        let quoted = #"{"timestamp":"2026-12-25T00:45:05.640Z","type":"response_item","payload":{"type":"message","text":"usage_limit_exceeded"}}"#
        XCTAssertNil(stop(stopped, started))
        XCTAssertNil(stop(stopped, started, done))
        XCTAssertNil(stop(quoted))
        XCTAssertNil(stop(stopped, meta: meta.replacingOccurrences(of: "Codex Desktop", with: "codex_cli_rs")))
        XCTAssertNil(stop(stopped, meta: meta.replacingOccurrences(of: #""user""#, with: #""subagent""#)))
    }

    private func account(_ key: String, _ short: Double, _ weekly: Double, active: Bool = false, status: String = "ok")
        -> Account
    {
        Account(
            accountKey: key, email: key, alias: nil, accountName: nil, plan: nil, planExpiresAt: nil, active: active,
            usage: Usage(
                primary: UsageWindow(usedPercent: short, windowMinutes: 300, resetsAt: nil),
                secondary: UsageWindow(usedPercent: weekly, windowMinutes: 10080, resetsAt: nil),
                refresh: UsageRefresh(status: status)))
    }

    func testPicksAccountWithMostLeftInItsTighterLimit() {
        let accounts = [
            account("active", 0, 0, active: true), account("weekly-out", 0, 95), account("balanced", 40, 50),
            account("uneven", 0, 70), account("unknown", 0, 0, status: "http_error"),
        ]
        XCTAssertEqual(Account.best(in: accounts)?.accountKey, "balanced")
        XCTAssertNil(Account.best(in: [accounts[0], accounts[1], accounts[4]]))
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

    final class FakeApp: SignInApp {
        var signInFails = false
        func waitForSignIn() async throws {
            log.events.append("signed in")
            if signInFails { throw CodexAuthError.failed("Sign-in timed out") }
        }
        var name = "ChatGPT"
        var launchFails = false
        private var prefix: String { name == "ChatGPT" ? "" : "Skydive " }
        var isRunning = true
        var quitsPolitely = true
        let log: Log
        init(_ log: Log) { self.log = log }
        func quit(force: Bool) async -> Bool {
            log.events.append(prefix + (force ? "force" : "quit"))
            if quitsPolitely || force { isRunning = false }
            return !isRunning
        }
        func launch() async throws {
            log.events.append(prefix + "launch")
            if launchFails { throw CodexAuthError.failed("Launch failed") }
            isRunning = true
        }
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
        _ configure: (FakeApp) -> Void = { _ in }, companion: ((FakeApp) -> Void)? = nil,
        fails: Bool = false, helperFails: Bool = false, stuck: StuckAppChoice = .cancel
    ) async -> (events: [String], result: Result<Bool, Error>) {
        let log = Log()
        let app = FakeApp(log)
        configure(app)
        let skydive = companion.map { setup in
            let other = FakeApp(log)
            other.name = "Skydive"
            setup(other)
            return other
        }
        let activator = AccountActivator(app: app, companion: skydive,
            accounts: FakeAccounts(log: log, fails: fails)) {
                log.events.append("helper")
                if helperFails { throw CodexAuthError.failed("Helper failed") }
            }
        do {
            let done = try await activator.activate("k", whenStuck: { _ in stuck }, onWarning: { _ in log.events.append("warning") })
            return (log.events, .success(done))
        } catch {
            return (log.events, .failure(error))
        }
    }

    func testQuitsBeforeSwitchingThenLaunches() async {
        let run = await activate()
        XCTAssertEqual(run.events, ["quit", "switch k", "launch"])
    }

    func testRestartsBothAppsAroundOneSwitch() async throws {
        let run = await activate(companion: { _ in })
        XCTAssertEqual(run.events, ["Skydive quit", "quit", "switch k", "launch", "signed in", "helper", "Skydive launch"])
        XCTAssertTrue(try run.result.get())
    }

    func testOpensClosedSkydiveAfterSwitch() async {
        let run = await activate(companion: { $0.isRunning = false })
        XCTAssertEqual(run.events, ["quit", "switch k", "launch", "signed in", "helper", "Skydive launch"])
    }

    func testCancelRestoresAlreadyClosedSkydive() async throws {
        let run = await activate({ $0.quitsPolitely = false }, companion: { _ in })
        XCTAssertEqual(run.events, ["Skydive quit", "quit", "Skydive launch"])
        XCTAssertFalse(try run.result.get())
    }

    func testFailedSwitchRestoresOnlyRunningSkydive() async {
        let run = await activate({ $0.isRunning = false }, companion: { _ in }, fails: true)
        XCTAssertEqual(run.events, ["Skydive quit", "switch k", "Skydive launch"])
        XCTAssertThrowsError(try run.result.get())
    }

    func testFailedSkydiveLaunchStillOpensChatGPT() async {
        let run = await activate(companion: { $0.launchFails = true })
        XCTAssertEqual(run.events.suffix(2), ["Skydive launch", "warning"])
    }

    func testSignInTimeoutLeavesSkydiveClosed() async {
        let run = await activate({ $0.signInFails = true }, companion: { _ in })
        XCTAssertEqual(run.events, ["Skydive quit", "quit", "switch k", "launch", "signed in", "warning"])
    }

    func testHelperFailureLeavesSkydiveClosed() async {
        let run = await activate(companion: { _ in }, helperFails: true)
        XCTAssertEqual(run.events, ["Skydive quit", "quit", "switch k", "launch", "signed in", "helper", "warning"])
    }

    func testChatGPTLaunchFailureStopsSequence() async {
        let run = await activate({ $0.launchFails = true }, companion: { _ in })
        XCTAssertEqual(run.events, ["Skydive quit", "quit", "switch k", "launch"])
        XCTAssertThrowsError(try run.result.get())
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

final class ChatGPTSignInTests: XCTestCase {
    func testRequiresFreshSuccessfulLookupFromNewProcess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("2026/12/26")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("codex-desktop-test-123-t0-i1-0.log")
        let start = ISO8601DateFormatter().date(from: "2026-12-26T16:55:14Z")!
        func ready(_ pid: Int32 = 123) -> Bool {
            ChatGPTSignIn.confirmed(logs: root, pid: pid, since: start, now: start.addingTimeInterval(20))
        }
        let line = "2026-12-26T16:55:23.779Z info [chatgpt-account-lookup] completed authenticatedAccountPresent=true authMethod=chatgpt result=succeeded"
        for invalid in [line.replacingOccurrences(of: "23.779", with: "11.779"),
                        line.replacingOccurrences(of: "true", with: "false"),
                        line.replacingOccurrences(of: "succeeded", with: "failed")] {
            try Data(invalid.utf8).write(to: file)
            XCTAssertFalse(ready())
        }
        try Data(line.utf8).write(to: file)
        XCTAssertFalse(ready(23))
        XCTAssertTrue(ready())
    }
}
