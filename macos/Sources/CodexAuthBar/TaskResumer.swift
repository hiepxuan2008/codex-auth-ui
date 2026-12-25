import AppKit
import ApplicationServices
import CodexAuthBarCore

/// Reopens a stopped task in ChatGPT with a message filled in, then sends it.
@MainActor
struct TaskResumer {
    static let message = "continue"

    let app: ChatGPTApp

    static func isAllowed(askUser: Bool) -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": askUser] as CFDictionary)
    }

    /// Returns false when the message could not safely be sent.
    func resume(_ stop: QuotaStop) async -> Bool {
        guard let url = URL(string: "codex://threads/\(stop.threadID)?prompt=\(Self.message)"),
            await waitUntil(seconds: 30, { app.running?.isFinishedLaunching == true })
        else { return false }
        // A just-launched app drops links until its window is ready.
        try? await Task.sleep(for: .seconds(4))
        guard (try? await app.open(url)) != nil, Self.isAllowed(askUser: false) else { return false }
        guard await waitUntil(seconds: 25, { messageIsReady() }) else { return false }
        // Settle, then check again right before the key press.
        try? await Task.sleep(for: .milliseconds(500))
        guard messageIsReady(), pressReturn() else { return false }
        return await waitUntil(seconds: 15) { QuotaStop.read(stop.file) != stop }
    }

    /// ChatGPT is in front and the focused field holds exactly our message, so
    /// Return cannot send something the user is typing.
    private func messageIsReady() -> Bool {
        guard let running = app.running, running.isActive else { return false }
        let element = AXUIElementCreateApplication(running.processIdentifier)
        // Chromium apps only build their accessibility tree on request.
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return false }
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXValueAttribute as CFString, &value)
        return (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == Self.message
    }

    private func pressReturn() -> Bool {
        guard let pid = app.running?.processIdentifier,
            let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false)
        else { return false }
        // Modifiers the user happens to hold must not change what Return does.
        down.flags = []
        up.flags = []
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    private func waitUntil(seconds: Int, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<(seconds * 4) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return condition()
    }
}
