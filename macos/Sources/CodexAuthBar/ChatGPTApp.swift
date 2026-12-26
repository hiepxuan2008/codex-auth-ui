import AppKit
import CodexAuthBarCore

/// The ChatGPT desktop app, which ships under the Codex bundle identifier.
@MainActor
final class ChatGPTApp: MacApp {
    init() {
        let target = ProcessInfo.processInfo.environment["CODEX_AUTH_BAR_TARGET_BUNDLE_ID"]
        super.init(name: "ChatGPT", bundleIdentifier: target ?? "com.openai.codex")
    }

    var skydiveApp: MacApp? {
        // A stand-in target must never restart the user's real apps.
        guard ProcessInfo.processInfo.environment["CODEX_AUTH_BAR_TARGET_BUNDLE_ID"] == nil else {
            return nil
        }
        let app = MacApp(name: "Skydive", bundleIdentifier: "com.openai.sky.dive",
            bundledURL: url?.appendingPathComponent("Contents/Resources/Skydive.app"))
        return app.url == nil ? nil : app
    }

    /// Opens a link in this app, whichever app is registered for its scheme.
    func open(_ link: URL) async throws {
        guard let url else { throw CodexAuthError.failed("The ChatGPT app was not found.") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await NSWorkspace.shared.open([link], withApplicationAt: url, configuration: configuration)
    }

    var bundledCodexDirectory: String? {
        url?.appendingPathComponent("Contents/Resources/codex-cli/bin").path
    }
}

@MainActor
class MacApp: DesktopApp {
    let name: String
    private let bundleIdentifier: String
    private let bundledURL: URL?

    init(name: String, bundleIdentifier: String, bundledURL: URL? = nil) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.bundledURL = bundledURL.flatMap {
            Bundle(url: $0)?.bundleIdentifier == bundleIdentifier ? $0 : nil
        }
    }

    /// Remembered so the same copy is reopened if several are installed.
    private var lastURL: URL?

    private var instances: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }
    }

    fileprivate var url: URL? {
        instances.first?.bundleURL ?? lastURL ?? bundledURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    var isRunning: Bool { !instances.isEmpty }

    var running: NSRunningApplication? { instances.first }

    func quit(force: Bool) async -> Bool {
        lastURL = url
        for instance in instances {
            _ = force ? instance.forceTerminate() : instance.terminate()
        }
        for _ in 0..<75 where isRunning {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard !isRunning else { return false }
        // Its Codex helper processes can outlive the window briefly and may
        // still write auth.json.
        for _ in 0..<25 where hasHelperProcesses {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return true
    }

    func launch() async throws {
        guard let url else {
            throw CodexAuthError.failed("The account is active, but the \(name) app was not found.")
        }
        do {
            try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } catch {
            // Launch Services can still be tearing down the previous instance.
            try await Task.sleep(for: .seconds(1))
            try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    private var hasHelperProcesses: Bool {
        guard let prefix = lastURL?.appendingPathComponent("Contents/Resources/codex-cli/").path else {
            return false
        }
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: 4096)
        return pids.prefix(Int(max(0, count))).contains { pid in
            proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
                && String(cString: buffer).hasPrefix(prefix)
        }
    }
}
