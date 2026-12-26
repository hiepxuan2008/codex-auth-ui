import AppKit
import CodexAuthBarCore

@MainActor
final class MenuController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let chatGPT = ChatGPTApp()
    private let client: CodexAuthClient
    private let activator: AccountActivator
    private let skydiveClient = SkydiveClient()

    private var accounts: [Account] = []
    private var skydive: [String: SkydiveUsage] = [:]
    private var updatedAt: Date?
    private var listError: String?
    private var isRefreshing = false
    /// Set when the menu asks for usage while stored accounts are still loading.
    private var wantsUsage = false
    /// Describes the running operation. Account actions are hidden meanwhile,
    /// because codex-auth commands must not overlap.
    private var activity: String?
    private var login: Task<Void, Never>?

    private static let autoSwitchKey = "autoSwitch"
    private var watcher: DirectoryWatcher?
    private var watchingSince = Date()
    /// Tasks the quota stopped that have not been dealt with yet, by thread.
    private var stops: [String: QuotaStop] = [:]
    /// Later writes to a session log must not report the same stop again.
    private var handledStops: [String: Date] = [:]
    private var autoSwitches: [Date] = []

    /// Reopening the menu within this time reuses the previous result.
    private let refreshInterval: TimeInterval = 30

    override init() {
        client = CodexAuthClient(bundledCodex: chatGPT.bundledCodexDirectory)
        activator = AccountActivator(app: chatGPT, companion: chatGPT.skydiveApp, accounts: client,
            restartHelper: { try await ChatGPTApp.restartSkydiveHelper() })
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        render()
        refresh(usage: false)
        if UserDefaults.standard.bool(forKey: Self.autoSwitchKey) { startWatching() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if updatedAt.map({ Date().timeIntervalSince($0) > refreshInterval }) ?? true {
            refresh(usage: true)
        }
        render()
    }

    // MARK: - Loading

    private func refresh(usage: Bool) {
        guard activity == nil else { return }
        if usage { wantsUsage = true }
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            // Stored accounts are instant; usage needs a network round trip.
            await load(usage: false)
            if wantsUsage, listError == nil {
                async let latestSkydive = skydiveClient.usage(for: accounts)
                await load(usage: true)
                skydive = await latestSkydive
                if listError == nil { updatedAt = Date() }
            }
            wantsUsage = false
            isRefreshing = false
            render()
        }
    }

    private func load(usage: Bool) async {
        do {
            accounts = try await client.list(refresh: usage)
            listError = nil
        } catch {
            listError = error.localizedDescription
        }
        render()
    }

    // MARK: - Rendering

    private func render() {
        let symbol = activity == nil ? "person.2.circle" : "arrow.triangle.2.circlepath"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Codex accounts")
        statusItem.button?.toolTip = activity ?? "Codex accounts"

        menu.removeAllItems()
        renderAccounts()
        if accounts.isEmpty, listError == nil {
            addNote(updatedAt == nil && isRefreshing ? "Loading…" : "No accounts yet")
        }
        if let listError {
            add(to: menu, "Could not load accounts…", #selector(showListError)).toolTip = listError
        }

        menu.addItem(.separator())
        if let activity {
            addNote(activity)
            if login != nil { add(to: menu, "Cancel Login", #selector(cancelLogin)) }
        } else {
            add(to: menu, "Log In to New Account…", #selector(startLogin))
            let delete = add(to: menu, "Delete Account", nil)
            delete.isEnabled = !accounts.isEmpty
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for account in accounts {
                add(to: submenu, account.title(among: accounts) + "…", #selector(deleteAccount), account)
            }
            delete.submenu = submenu
        }

        menu.addItem(.separator())
        let auto = add(to: menu, "Switch Automatically When Out of Quota", #selector(toggleAutoSwitch))
        auto.state = watcher == nil ? .off : .on
        auto.toolTip = "Restarts \(activator.appNames) on the account with the most left, then continues the stopped tasks"

        menu.addItem(.separator())
        if isRefreshing {
            addNote("Updating usage…")
        } else if let updatedAt {
            addNote("Updated \(updatedAt.formatted(date: .omitted, time: .shortened))")
        }
        let quit = add(to: menu, "Quit Codex Accounts", #selector(quitSelf))
        quit.keyEquivalent = "q"
        // Quitting halfway through a switch would leave the apps closed.
        quit.isEnabled = activity == nil || login != nil
    }

    private func renderAccounts() {
        // The trial is temporary, so its column only exists while it has data.
        let showsSkydive = !skydive.isEmpty
        let rows = accounts.map { account in
            AccountRow(
                title: account.title, detail: account.detail,
                warning: account.usageUpdateFailed, enabled: activity == nil,
                cells: [account.limit(minutes: 300), account.limit(minutes: 10080)]
                    + (showsSkydive ? [skydive[account.accountKey]?.cell() ?? .unknown] : []),
                billing: BillingDate(account))
        }
        let headings = ["5h", "Weekly"] + (showsSkydive ? ["Skydive"] : [])
        let showsBilling = rows.contains { $0.billing != nil }
        let table = AccountTable(headings: headings + (showsBilling ? ["Next bill"] : []), rows: rows)
        if !accounts.isEmpty {
            let header = add(to: menu, "Accounts", nil)
            header.isEnabled = false
            header.toolTip = "Share left of each limit, and the time until it resets"
            header.attributedTitle = table.header()
        }
        for (account, row) in zip(accounts, rows) {
            let item = add(to: menu, account.title(among: accounts), #selector(selectAccount), account)
            item.state = account.active ? .on : .off
            item.isEnabled = row.enabled
            item.attributedTitle = table.title(row)
            let limits = zip(headings, row.cells).map { "\($0): \($1.description())" }
                + [row.billing.map { "Next bill: \($0.description())" }].compactMap { $0 }
            let warning = row.warning ? ["Usage could not be updated, so older numbers are shown."] : []
            item.toolTip = ([account.email, account.detail, ""] + limits + warning).joined(separator: "\n")
            item.setAccessibilityLabel(([item.title, row.detail] + limits + warning).joined(separator: ", "))
        }
    }

    @discardableResult
    private func add(
        to menu: NSMenu, _ title: String, _ action: Selector?, _ account: Account? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = account
        menu.addItem(item)
        return item
    }

    private func addNote(_ title: String) {
        add(to: menu, title, nil).isEnabled = false
    }

    // MARK: - Actions

    @objc private func selectAccount(_ sender: NSMenuItem) {
        guard let account = sender.representedObject as? Account else { return }
        let name = account.title(among: accounts)
        if activator.isRunning {
            let title = account.active ? "Restart \(activator.appNames)?" : "Switch to \(name)?"
            guard confirm(title, "This will restart \(activator.appNames). Any running tasks will stop.",
                button: account.active ? "Restart" : "Switch")
            else { return }
        }
        runOperation("Switching to \(name)…") { try await self.activate(account.accountKey) }
    }

    @objc private func startLogin() {
        login = runOperation("Finish logging in in your browser…") {
            try await self.client.login()
            self.login = nil
            let accounts = try await self.client.list(refresh: false)
            self.accounts = accounts
            guard let active = accounts.first(where: \.active) else { return }
            try await self.offerRestart("Logged in as \(active.title(among: accounts))", active.accountKey)
        }
        render()
    }

    @objc private func cancelLogin() {
        login?.cancel()
    }

    @objc private func deleteAccount(_ sender: NSMenuItem) {
        guard let account = sender.representedObject as? Account else { return }
        let name = account.title(among: accounts)
        var detail = "Its saved login is removed from this Mac. The ChatGPT account itself is not affected."
        if account.active, accounts.count > 1 {
            detail += " This is the active account, so another one becomes active."
        }
        guard confirm("Delete \(name)?", detail, button: "Delete", destructive: true) else { return }
        runOperation("Deleting \(name)…") {
            let newActive = try await self.client.remove(account.accountKey)
            guard account.active, let newActive else { return }
            self.accounts = try await self.client.list(refresh: false)
            let next = self.accounts.first { $0.accountKey == newActive }
            try await self.offerRestart(
                "\(next?.title(among: self.accounts) ?? "Another account") is now active", newActive)
        }
    }

    @objc private func showListError() {
        alert("Could not load accounts", listError ?? "")
    }

    @objc private func quitSelf() {
        guard let login else { return NSApp.terminate(nil) }
        // Let the login process stop and clean up after itself first.
        login.cancel()
        Task {
            await login.value
            NSApp.terminate(nil)
        }
    }

    // MARK: - Operations

    @discardableResult
    private func runOperation(_ activity: String, _ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        self.activity = activity
        render()
        return Task {
            do {
                try await operation()
            } catch is CancellationError {
            } catch {
                alert("Something went wrong", error.localizedDescription)
            }
            self.activity = nil
            login = nil
            await load(usage: false)
            considerAutoSwitch()
        }
    }

    @discardableResult
    private func activate(_ accountKey: String) async throws -> Bool {
        try await activator.activate(
            accountKey,
            whenStuck: { name in
                switch self.alert(
                    "\(name) is still open", "It may be waiting for you to confirm quitting.",
                    buttons: ["Keep Waiting", "Force Quit", "Cancel"])
                {
                case .alertFirstButtonReturn: return .wait
                case .alertSecondButtonReturn: return .forceQuit
                default: return .cancel
                }
            },
            onWarning: { self.alert("Account switched", $0) })
    }

    /// The running app keeps the old account until it restarts.
    private func offerRestart(_ title: String, _ accountKey: String) async throws {
        guard activator.isRunning else { return }
        guard confirm(title, "Restart \(activator.appNames) to use this account. Any running tasks will stop.",
            button: "Restart", cancel: "Later")
        else { return }
        activity = "Restarting \(activator.appNames)…"
        render()
        try await activate(accountKey)
    }

    // MARK: - Automatic switching

    @objc private func toggleAutoSwitch() {
        if watcher != nil {
            stopWatching()
        } else {
            guard confirm(
                "Switch automatically when out of quota?",
                """
                When ChatGPT stops a task because the quota ran out, Codex Accounts restarts \(activator.appNames) on another account and \
                "\(TaskResumer.message)" is sent to that task. Any other running tasks will stop. You get 10 \
                seconds to cancel each time.

                Switching accounts to get around usage limits may break OpenAI's terms and could get your \
                accounts suspended.

                Sending the message needs Accessibility permission, which macOS asks for next.
                """,
                button: "Turn On")
            else { return }
            startWatching()
            if watcher != nil { _ = TaskResumer.isAllowed(askUser: true) }
        }
        UserDefaults.standard.set(watcher != nil, forKey: Self.autoSwitchKey)
        render()
    }

    private func startWatching() {
        watchingSince = Date()
        watcher = DirectoryWatcher(CodexHome.url().appendingPathComponent("sessions")) { files in
            MainActor.assumeIsolated { [weak self] in self?.sessionsChanged(files) }
        }
        if watcher == nil { alert("Could not watch ChatGPT tasks", "Automatic switching is off.") }
    }

    private func stopWatching() {
        watcher = nil
        stops = [:]
    }

    private func sessionsChanged(_ files: [URL]) {
        for file in files {
            guard let stop = QuotaStop.read(file), stop.stoppedAt > watchingSince,
                handledStops[stop.threadID] != stop.stoppedAt
            else { continue }
            stops[stop.threadID] = stop
        }
        considerAutoSwitch()
    }

    private func considerAutoSwitch() {
        guard watcher != nil, !stops.isEmpty, activity == nil else { return }
        runOperation("Out of quota, finding another account…") {
            let switched: Bool
            do {
                // Tasks on the same account tend to stop together.
                try await Task.sleep(for: .seconds(3))
                switched = try await self.switchToBestAccount()
            } catch {
                // Otherwise the same stops would trigger another attempt.
                _ = self.takeStops()
                throw error
            }
            // Includes tasks that stopped while the switch was under way.
            let stopped = self.takeStops()
            if switched { await self.continueTasks(stopped) }
        }
    }

    private func takeStops() -> [QuotaStop] {
        defer { stops = [:] }
        for stop in stops.values { handledStops[stop.threadID] = stop.stoppedAt }
        return Array(stops.values)
    }

    private func switchToBestAccount() async throws -> Bool {
        accounts = try await client.list(refresh: true)
        // The user may have switched already.
        guard let active = accounts.first(where: \.active), !active.hasRoom() else { return false }
        guard let next = Account.best(in: accounts) else {
            alert("Out of quota", "No other account has at least 10% left, so nothing was switched.",
                takeFocus: false)
            return false
        }
        // Something is wrong if accounts keep running out this quickly.
        autoSwitches.removeAll { $0.timeIntervalSinceNow < -600 }
        guard autoSwitches.count < 3 else {
            stopWatching()
            UserDefaults.standard.set(false, forKey: Self.autoSwitchKey)
            alert("Automatic switching was turned off", "It switched 3 times within 10 minutes.",
                takeFocus: false)
            return false
        }
        guard countDown(to: next) else { return false }
        autoSwitches.append(Date())
        activity = "Switching to \(next.title(among: accounts))…"
        render()
        return try await activate(next.accountKey)
    }

    private func continueTasks(_ stopped: [QuotaStop]) async {
        activity = "Continuing stopped tasks…"
        render()
        var unsent = 0
        for stop in stopped where await !TaskResumer(app: chatGPT).resume(stop) { unsent += 1 }
        guard unsent > 0 else { return }
        alert(
            "Account switched, but \(unsent == 1 ? "a task was" : "\(unsent) tasks were") not continued",
            TaskResumer.isAllowed(askUser: false)
                ? "Open the task in ChatGPT and send \"\(TaskResumer.message)\" yourself."
                : "Allow Codex Accounts in System Settings > Privacy & Security > Accessibility.",
            takeFocus: false)
    }

    /// Returns false if the user cancels. Does not take keyboard focus, so
    /// typing elsewhere cannot answer it.
    private func countDown(to account: Account) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Out of quota. Switching to \(account.title(among: accounts))"
        alert.addButton(withTitle: "Switch Now").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        var seconds = 10
        let update = {
            alert.informativeText = "Restarting \(self.activator.appNames) in \(seconds) seconds. Any running tasks will stop."
        }
        update()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                seconds -= 1
                update()
                if seconds <= 0 { NSApp.stopModal(withCode: .alertFirstButtonReturn) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        alert.window.level = .floating
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Alerts

    private func confirm(
        _ title: String, _ detail: String, button: String, cancel: String = "Cancel", destructive: Bool = false
    ) -> Bool {
        alert(title, detail, buttons: [button, cancel], destructive: destructive) == .alertFirstButtonReturn
    }

    @discardableResult
    private func alert(
        _ title: String, _ detail: String, buttons: [String] = ["OK"], destructive: Bool = false,
        takeFocus: Bool = true
    ) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        for button in buttons { alert.addButton(withTitle: button) }
        if destructive {
            // Return must not delete by accident.
            alert.buttons[0].hasDestructiveAction = true
            alert.buttons[0].keyEquivalent = ""
        }
        if let last = alert.buttons.last, buttons.count > 1 { last.keyEquivalent = "\u{1b}" }
        if takeFocus {
            NSApp.activate(ignoringOtherApps: true)
        } else {
            alert.window.level = .floating
        }
        return alert.runModal()
    }
}
