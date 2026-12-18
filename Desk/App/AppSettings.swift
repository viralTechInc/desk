import AppKit
import SwiftUI
import Observation

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Which model thinks about the week in the weekly review.
enum AIProvider: String, CaseIterable, Identifiable {
    case apple, claude
    var id: String { rawValue }
    var label: String {
        switch self {
        case .apple: "Apple Intelligence on this Mac"
        case .claude: "Claude, with your own API key"
        }
    }
}

/// The language Desk transcribes speech in (one at a time; the on-device model is per language).
enum VoiceLanguage: String, CaseIterable, Identifiable {
    case system, englishUS = "en-US", englishCA = "en-CA", frenchCA = "fr-CA", frenchFR = "fr-FR"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "Same as the Mac (\(Locale.current.localizedString(forIdentifier: Locale.current.identifier) ?? Locale.current.identifier))"
        case .englishUS: "English (US)"
        case .englishCA: "English (Canada)"
        case .frenchCA: "Français (Canada)"
        case .frenchFR: "Français (France)"
        }
    }
    var locale: Locale { self == .system ? Locale.current : Locale(identifier: rawValue) }
    /// The language's English name ("French"), for telling an AI model what the meeting is in.
    var englishName: String {
        let code = locale.language.languageCode?.identifier ?? "en"
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }
    /// Whether the transcript will be in English (the copilot needs no language note then).
    var isEnglish: Bool { locale.language.languageCode?.identifier == "en" }
}

/// The keys that start dictation from any app.
enum DictationTrigger: String, CaseIterable, Identifiable {
    /// Left ⌘ and right ⌘ together (needs Accessibility to see keys typed in other apps).
    case bothCommands = "commands"
    /// ⌃⌥D, a regular hot key (no permission needed).
    case controlOptionD = "ctrlOptD"
    case off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .bothCommands: "Both ⌘ keys together"
        case .controlOptionD: "⌃⌥D"
        case .off: "Off"
        }
    }
    /// Short form for hints ("⌘+⌘ send").
    var display: String {
        switch self {
        case .bothCommands: "⌘+⌘"
        case .controlOptionD: "⌃⌥D"
        case .off: ""
        }
    }
}

/// Where dictated words go.
enum DictationDestination: String, CaseIterable, Identifiable {
    /// The text box with the cursor, in whatever app was in front when you started.
    case whereTyping = "typing"
    /// The Claude app's message box, wherever you were.
    case claude
    var id: String { rawValue }
    var label: String {
        switch self {
        case .whereTyping: "The text box I'm typing in"
        case .claude: "The Claude app"
        }
    }
}

/// Minimal user preferences, persisted in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    /// What is actually on screen now: the chosen theme, or the system's when set to System.
    var effectiveColorScheme: ColorScheme {
        if let scheme = appearance.colorScheme { return scheme }
        let match = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua ? .dark : .light
    }

    /// Flips between light and dark from whatever is showing; leaves System mode behind.
    func toggleAppearance() {
        appearance = effectiveColorScheme == .dark ? .light : .dark
    }

    @ObservationIgnored private let defaults: UserDefaults

    var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) } }
    var startHour: Int { didSet { defaults.set(startHour, forKey: Keys.startHour) } }
    var endHour: Int { didSet { defaults.set(endHour, forKey: Keys.endHour) } }
    var firstWeekday: Weekday { didSet { defaults.set(firstWeekday.rawValue, forKey: Keys.firstWeekday) } }
    var showWeeklyIntentions: Bool { didSet { defaults.set(showWeeklyIntentions, forKey: Keys.showIntentions) } }
    var hourHeight: Double { didSet { defaults.set(hourHeight, forKey: Keys.hourHeight) } }
    /// Pencil-hatch the hours and days that have passed and grey out their blocks.
    var shadeElapsed: Bool { didSet { defaults.set(shadeElapsed, forKey: Keys.shadeElapsed) } }
    var aiProvider: AIProvider { didSet { defaults.set(aiProvider.rawValue, forKey: Keys.aiProvider) } }
    var claudeModel: String { didSet { defaults.set(claudeModel, forKey: Keys.claudeModel) } }
    var voiceLanguage: VoiceLanguage { didSet { defaults.set(voiceLanguage.rawValue, forKey: Keys.voiceLanguage) } }
    /// The language meetings are transcribed in: the last one picked in the "New meeting"
    /// sheet (dictation has its own, `voiceLanguage`).
    var meetingLanguage: VoiceLanguage { didSet { defaults.set(meetingLanguage.rawValue, forKey: Keys.meetingLanguage) } }
    /// Keep each meeting's audio on this Mac, so it can be transcribed again later.
    var keepMeetingAudio: Bool { didSet { defaults.set(keepMeetingAudio, forKey: Keys.keepMeetingAudio) } }
    /// The keys that start and stop dictation from any app.
    var dictationTrigger: DictationTrigger { didSet { defaults.set(dictationTrigger.rawValue, forKey: Keys.dictationTrigger) } }
    /// Where dictation started with those keys ends up.
    var dictationDestination: DictationDestination { didSet { defaults.set(dictationDestination.rawValue, forKey: Keys.dictationDestination) } }
    /// Record the Mac's audio (the other people on a call) as well as the microphone.
    var recordSystemAudio: Bool { didSet { defaults.set(recordSystemAudio, forKey: Keys.recordSystemAudio) } }
    /// Whether a Claude key sits in the keychain; the key itself is read only when a request goes out.
    private(set) var claudeKeyPresent: Bool

    static let claudeKeyAccount = "claude-api-key"

    /// Stores (or, with nil / blank, removes) the Claude key in the keychain.
    func setClaudeKey(_ key: String?) {
        if let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Keychain.write(key, account: Self.claudeKeyAccount)
        } else {
            Keychain.delete(Self.claudeKeyAccount)
        }
        claudeKeyPresent = Keychain.read(Self.claudeKeyAccount) != nil
    }

    /// The advisor behind the weekly review's check step, or nil when none can run right now.
    func makeAdvisor() -> (any WeekAdvisor)? {
        switch aiProvider {
        case .claude:
            guard let key = Keychain.read(Self.claudeKeyAccount) else { return nil }
            let model = claudeModel.trimmingCharacters(in: .whitespaces)
            return ClaudeWeekAdvisor(client: ClaudeClient(apiKey: key, model: model.isEmpty ? ClaudeClient.defaultModel : model))
        case .apple:
            return AppleWeekAdvisor.isAvailable ? AppleWeekAdvisor() : nil
        }
    }

    enum Keys {
        static let appearance = "appearance"
        static let startHour = "visibleStartHour"
        static let endHour = "visibleEndHour"
        static let firstWeekday = "firstWeekday"
        static let showIntentions = "showWeeklyIntentions"
        static let hourHeight = "hourHeight"
        static let shadeElapsed = "shadeElapsed"
        static let aiProvider = "ai.provider"
        static let claudeModel = "ai.claudeModel"
        static let voiceLanguage = "voice.language"
        static let dictationTrigger = "voice.trigger"
        static let dictationDestination = "voice.destination"
        static let recordSystemAudio = "voice.recordSystemAudio"
        static let meetingLanguage = "voice.meetingLanguage"
        static let keepMeetingAudio = "voice.keepMeetingAudio"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = Appearance(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        let s = defaults.object(forKey: Keys.startHour) as? Int ?? 6
        let e = defaults.object(forKey: Keys.endHour) as? Int ?? 22
        let clampedStart = min(max(s, 0), 23)
        startHour = clampedStart
        endHour = min(max(e, clampedStart + 1), 24)
        firstWeekday = Weekday(rawValue: defaults.object(forKey: Keys.firstWeekday) as? Int ?? 2) ?? .monday
        showWeeklyIntentions = defaults.object(forKey: Keys.showIntentions) as? Bool ?? true
        hourHeight = defaults.object(forKey: Keys.hourHeight) as? Double ?? 0
        shadeElapsed = defaults.object(forKey: Keys.shadeElapsed) as? Bool ?? true
        aiProvider = AIProvider(rawValue: defaults.string(forKey: Keys.aiProvider) ?? "") ?? .apple
        claudeModel = defaults.string(forKey: Keys.claudeModel) ?? ClaudeClient.defaultModel
        claudeKeyPresent = Keychain.read(Self.claudeKeyAccount) != nil
        let storedVoiceLanguage = VoiceLanguage(rawValue: defaults.string(forKey: Keys.voiceLanguage) ?? "") ?? .system
        voiceLanguage = storedVoiceLanguage
        dictationTrigger = DictationTrigger(rawValue: defaults.string(forKey: Keys.dictationTrigger) ?? "") ?? .bothCommands
        dictationDestination = DictationDestination(rawValue: defaults.string(forKey: Keys.dictationDestination) ?? "") ?? .whereTyping
        recordSystemAudio = defaults.object(forKey: Keys.recordSystemAudio) as? Bool ?? true
        meetingLanguage = VoiceLanguage(rawValue: defaults.string(forKey: Keys.meetingLanguage) ?? "") ?? storedVoiceLanguage
        keepMeetingAudio = defaults.object(forKey: Keys.keepMeetingAudio) as? Bool ?? true
    }

    /// Minimum hour height when fitting; below this the grid scrolls instead.
    static let minimumHourHeight: CGFloat = 22

    /// `hourHeight == 0` means "fit the visible hours into the available height" so the
    /// whole day is on screen without scrolling.
    func geometry(fitting availableHeight: CGFloat) -> TimelineGeometry {
        let hours = CGFloat(max(endHour - startHour, 1))
        let height: CGFloat
        if hourHeight > 0 {
            height = hourHeight
        } else {
            height = max(Self.minimumHourHeight, (availableHeight / hours).rounded(.down))
        }
        return TimelineGeometry(startHour: startHour, endHour: endHour, hourHeight: height)
    }
}
