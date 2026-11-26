import AppKit
import ApplicationServices

/// Puts text into the Claude desktop app's message box. The text always goes on the
/// clipboard; with Accessibility permission Desk also brings Claude forward and presses ⌘V,
/// otherwise it brings Claude forward and you paste.
@MainActor
enum ClaudeHandoff {
    static let bundleID = "com.anthropic.claudefordesktop"

    enum Outcome: Equatable {
        case pasted
        /// Claude is in front with the text on the clipboard; ⌘V is up to you.
        case copied
        /// Claude isn't installed: the text is only on the clipboard.
        case noClaude
    }

    static var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }

    /// Whether Desk may press ⌘V for you (System Settings → Privacy & Security → Accessibility).
    static var canAutoPaste: Bool { AXIsProcessTrusted() }

    /// Opens System Settings at Privacy & Security → Accessibility. macOS doesn't show its own
    /// "would like to control this computer" prompt for sandboxed apps, so the call that asks
    /// for it only (sometimes) adds Desk to the list; the page is opened either way.
    static func requestAutoPaste() {
        let key = "AXTrustedCheckOptionPrompt" as CFString // kAXTrustedCheckOptionPrompt
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        let pages = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        ]
        for page in pages {
            if let url = URL(string: page), NSWorkspace.shared.open(url) { return }
        }
    }

    /// Selects this copy of Desk in the Finder, ready to drag into the Accessibility list.
    static func revealDeskInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    static func deliver(_ text: String) async -> Outcome {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return .noClaude }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            running.activate()
        } else {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        }
        // Wait (up to ~4 s for a cold launch) until Claude is really in front before pasting.
        for _ in 0..<40 {
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID, canAutoPaste else { return .copied }
        try? await Task.sleep(for: .milliseconds(200))
        pressCommandV()
        return .pasted
    }

    /// Pastes into whatever text box has the cursor in `app` (the app that was in front when
    /// you started talking). Inside Desk itself the text goes straight into the focused text
    /// view; elsewhere it's the clipboard plus ⌘V, which needs Accessibility permission.
    static func pasteWhereTyping(_ text: String, in app: NSRunningApplication?) async -> Outcome {
        if app == nil || app?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            if let view = NSApp.keyWindow?.firstResponder as? NSTextView, view.isEditable {
                view.insertText(text, replacementRange: view.selectedRange())
                return .pasted
            }
            copy(text)
            return .copied
        }
        copy(text)
        guard let app else { return .copied }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate()
            for _ in 0..<20 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard canAutoPaste else { return .copied }
        try? await Task.sleep(for: .milliseconds(120))
        pressCommandV()
        return .pasted
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func pressCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v: CGKeyCode = 9 // kVK_ANSI_V
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
