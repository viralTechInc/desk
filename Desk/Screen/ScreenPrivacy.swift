import Foundation

/// An app the screen recap never looks at.
struct PrivateApp: Codable, Hashable, Sendable, Identifiable {
    var bundleID: String
    var name: String
    var id: String { bundleID }

    /// Where passwords live, to begin with. The list is the person's to change.
    static let defaults: [PrivateApp] = [
        PrivateApp(bundleID: "com.apple.Passwords", name: "Passwords"),
        PrivateApp(bundleID: "com.apple.keychainaccess", name: "Keychain Access"),
        PrivateApp(bundleID: "com.1password.1password", name: "1Password"),
        PrivateApp(bundleID: "com.bitwarden.desktop", name: "Bitwarden"),
        PrivateApp(bundleID: "com.dashlane.Dashlane", name: "Dashlane"),
        PrivateApp(bundleID: "me.proton.pass.electron", name: "Proton Pass"),
    ]
}

/// What is kept out of the recap, and how words and titles are cleaned before they're saved.
enum ScreenPrivacy {
    /// In front while the Mac is locked or showing its screen saver: nobody is working.
    static let lockScreens: Set<String> = ["com.apple.loginwindow", "com.apple.ScreenSaver.Engine"]

    private static let browsers = ["com.apple.Safari", "com.google.Chrome", "org.mozilla.", "com.microsoft.edgemac",
                                   "com.brave.Browser", "company.thebrowser.", "com.operasoftware.", "com.vivaldi.", "org.chromium.",
                                   "com.duckduckgo.", "com.kagi.", "app.zen-browser.", "ai.perplexity.comet", "com.openai.atlas"]
    private static let titleMarks = ["(incognito)", "private browsing", "inprivate", "navigation privée"]
    private static let badges: Set<String> = ["private", "incognito", "inprivate", "private browsing", "privé", "privée",
                                              "navigation privée"]

    static func isBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return browsers.contains { bundleID.hasPrefix($0) }
    }

    /// A private window that says so in its title.
    static func isPrivateWindow(title: String?, bundleID: String?) -> Bool {
        guard isBrowser(bundleID), let title = title?.lowercased() else { return false }
        return titleMarks.contains { title.contains($0) }
    }

    /// A private window that says so at the top: Chrome's “Incognito” and Safari's “Private” badge.
    static func isPrivateWindow(topLines: [String], bundleID: String?) -> Bool {
        isBrowser(bundleID) && topLines.contains { badges.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }
    }

    /// Titles change with every unread count and spinner; those changes aren't new windows.
    static func cleanTitle(_ raw: String?) -> String? {
        guard var title = raw?.split(whereSeparator: \.isNewline).joined(separator: " ") else { return nil }
        title = title.replacingOccurrences(of: #"^\s*[\(\[]\d+\+?[\)\]]\s*"#, with: "", options: .regularExpression)
        title = String(title.drop { !$0.isLetter && !$0.isNumber })
        title = redact(title).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : String(title.prefix(160))
    }

    /// Hides what looks like a card number, a key or a typed password. A net for the obvious,
    /// not a promise: the private list is for what must never be read.
    static func redact(_ text: String) -> String {
        var out = text
        for (pattern, replacement) in [
            (#"\b\d(?:[ -]?\d){12,18}\b"#, "[number]"),
            (#"(?i)\b(password|passcode|mot de passe|secret|api[ _-]?key|token)\b(\s*[:=]\s*)\S+"#, "$1$2[hidden]"),
            (#"\b(?:sk|pk|ghp|gho|xox[abp]|AKIA|AIza)[-_A-Za-z0-9]{12,}"#, "[key]"),
            (#"\b(?=[A-Za-z0-9_-]*\d)(?=[A-Za-z0-9_-]*[A-Z])(?=[A-Za-z0-9_-]*[a-z])[A-Za-z0-9_-]{28,}\b"#, "[key]"),
        ] {
            out = out.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return out
    }
}
