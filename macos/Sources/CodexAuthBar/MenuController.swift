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

    /// Reopening the menu within this time reuses the previous result.
    private let refreshInterval: TimeInterval = 30

    override init() {
        client = CodexAuthClient(bundledCodex: chatGPT.bundledCodexDirectory)
        activator = AccountActivator(app: chatGPT, accounts: client)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        render()
        refresh(usage: false)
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
        if isRefreshing {
            addNote("Updating usage…")
        } else if let updatedAt {
            addNote("Updated \(updatedAt.formatted(date: .omitted, time: .shortened))")
        }
        let quit = add(to: menu, "Quit Codex Accounts", #selector(quitSelf))
        quit.keyEquivalent = "q"
        // Quitting halfway through a switch would leave ChatGPT closed.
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
        if chatGPT.isRunning {
            let title = account.active ? "Restart ChatGPT?" : "Switch to \(name)?"
            guard confirm(title, "ChatGPT will close and reopen. Any running tasks will stop.",
                button: account.active ? "Restart" : "Switch")
            else { return }
        }
        perform("Switching to \(name)…") { try await self.activate(account.accountKey) }
    }

    @objc private func startLogin() {
        login = perform("Finish logging in in your browser…") {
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
        perform("Deleting \(name)…") {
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
    private func perform(_ activity: String, _ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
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
        }
    }

    private func activate(_ accountKey: String) async throws {
        _ = try await activator.activate(
            accountKey,
            whenStuck: {
                switch self.alert(
                    "ChatGPT is still open", "It may be waiting for you to confirm quitting.",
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
        guard chatGPT.isRunning else { return }
        guard confirm(title, "Restart ChatGPT to use this account. Any running tasks will stop.",
            button: "Restart ChatGPT", cancel: "Later")
        else { return }
        activity = "Restarting ChatGPT…"
        render()
        try await activate(accountKey)
    }

    // MARK: - Alerts

    private func confirm(
        _ title: String, _ detail: String, button: String, cancel: String = "Cancel", destructive: Bool = false
    ) -> Bool {
        alert(title, detail, buttons: [button, cancel], destructive: destructive) == .alertFirstButtonReturn
    }

    @discardableResult
    private func alert(
        _ title: String, _ detail: String, buttons: [String] = ["OK"], destructive: Bool = false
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
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
}
