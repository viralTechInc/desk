import SwiftUI

/// Settings → Voice: the talk-to-Claude shortcut, the language, and meeting recording.
struct VoiceSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(VoiceController.self) private var voice
    @State private var autoPaste = ClaudeHandoff.canAutoPaste
    @State private var shortcutTaken = false
    @State private var systemAudioAllowed = RecordingPermissions.systemAudioAllowed
    @State private var audioSize = MeetingAudio.sizeText()

    var body: some View {
        @Bindable var settings = settings
        Form {
            if !VoiceController.isSupported {
                Section {
                    Text("Dictation and meeting transcripts use the on-device speech model in macOS 26 or later, which this Mac doesn't have.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Section("Dictation") {
                Picker("Start and stop with", selection: $settings.dictationTrigger) {
                    ForEach(DictationTrigger.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: settings.dictationTrigger) { shortcutTaken = !voice.applyShortcutSetting() }
                Picker("Words go to", selection: $settings.dictationDestination) {
                    ForEach(DictationDestination.allCases) { Text($0.label).tag($0) }
                }
                .disabled(settings.dictationTrigger == .off)
                Text(triggerHelp)
                    .font(.system(size: 11)).foregroundStyle(shortcutTaken ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent(settings.dictationTrigger == .bothCommands ? "Keys & pasting" : "Paste for me") {
                    if autoPaste {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        HStack(spacing: 6) {
                            Button("Show Desk in Finder") { ClaudeHandoff.revealDeskInFinder() }
                            Button("Open Accessibility Settings") { ClaudeHandoff.requestAutoPaste() }
                        }
                    }
                }
                if !autoPaste {
                    Text("In the list that opens, turn on Desk. If Desk isn't there, click + and choose Desk, or drag Desk in from the Finder window. When you rebuild from Xcode, switch it off and on again.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(autoPaste
                     ? "Desk can paste for you\(settings.dictationTrigger == .bothCommands ? " and hear both ⌘ keys in any app" : "")."
                     : (settings.dictationTrigger == .bothCommands
                        ? "Needed: allow Desk under System Settings → Privacy & Security → Accessibility. That lets Desk notice both ⌘ keys in other apps and press ⌘V for you. Until then they only work while Desk is in front, and the text waits on your clipboard."
                        : "Without this, the text waits on your clipboard and you press ⌘V. To let Desk paste, allow it under System Settings → Privacy & Security → Accessibility."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if settings.dictationDestination == .claude && !ClaudeHandoff.isInstalled {
                    Text("The Claude app isn't installed. Dictation will land on your clipboard.")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            Section("Language") {
                Picker("Dictation", selection: $settings.voiceLanguage) {
                    ForEach(VoiceLanguage.allCases) { Text($0.label).tag($0) }
                }
                Picker("Meetings", selection: $settings.meetingLanguage) {
                    ForEach(VoiceLanguage.allCases) { Text($0.label).tag($0) }
                }
                Text("Transcription happens on this Mac, one language at a time. Each meeting's language is picked in the New meeting sheet; this is the one it starts on. The first time you use a language, macOS downloads its speech model.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Meetings") {
                Toggle("Include the other people on the call", isOn: $settings.recordSystemAudio)
                Text(settings.recordSystemAudio
                     ? "Desk transcribes your microphone as “Me” and the Mac's audio (Zoom, Meet, Teams…) as “Them”. macOS asks once for Screen & System Audio Recording. Wear headphones, or your mic picks up the call too and lines appear twice."
                     : "Only your microphone is transcribed.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if settings.recordSystemAudio {
                    LabeledContent("Screen & System Audio Recording") {
                        if systemAudioAllowed {
                            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            HStack(spacing: 6) {
                                Button("Open Settings") { RecordingPermissions.openSystemAudioSettings() }
                                Button("Reopen Desk") { RecordingPermissions.reopenDesk() }
                            }
                        }
                    }
                    if !systemAudioAllowed {
                        Text("Turn on Desk in the list that opens. macOS only applies the switch when Desk starts, so once it's on, click Reopen Desk. If the switch is already on and this still says so, the permission belongs to another copy of Desk: remove Desk from the list with −, then reopen Desk and allow it when asked.")
                            .font(.system(size: 11)).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Toggle("Keep the audio", isOn: $settings.keepMeetingAudio)
                Text(settings.keepMeetingAudio
                     ? "Each meeting's sound is saved on this Mac (about 30 MB an hour for each side), so you can transcribe it again later in another language from the Meetings page. It's never synced or shared. Deleting a meeting deletes its audio."
                     : "Only the transcript is saved. A meeting recorded in the wrong language can't be transcribed again.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("Audio kept") {
                    HStack(spacing: 6) {
                        Text(audioSize).foregroundStyle(.secondary)
                        Button("Show in Finder") {
                            try? FileManager.default.createDirectory(at: MeetingAudio.root, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(MeetingAudio.root)
                        }
                    }
                }
                Text("Start from a meeting's popover on the timeline, the footer's record button, or Notebook ▸ Record Meeting. The transcript is saved on the meeting.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .disabled(!VoiceController.isSupported)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            autoPaste = ClaudeHandoff.canAutoPaste
            systemAudioAllowed = RecordingPermissions.systemAudioAllowed
            audioSize = MeetingAudio.sizeText()
        }
        .onAppear { shortcutTaken = settings.dictationTrigger == .controlOptionD && VoiceController.isSupported && !voice.shortcutIsActive }
    }

    private var triggerHelp: String {
        let where_ = settings.dictationDestination == .claude ? "into Claude's message box" : "into the text box you're typing in"
        switch settings.dictationTrigger {
        case .bothCommands:
            return "While Desk is open: press both ⌘ keys together, talk, press them again — or hold them, talk, and let go. What you said is pasted \(where_). Esc cancels."
        case .controlOptionD:
            return shortcutTaken
                ? "Another app already uses ⌃⌥D, so Desk couldn't take it. Pick both ⌘ keys instead, or use the mic button in Desk's footer."
                : "While Desk is open: press ⌃⌥D, talk, press it again — or hold it, talk, and let go. What you said is pasted \(where_). Esc cancels."
        case .off:
            return "The mic button in Desk's footer still works; it always sends to Claude."
        }
    }
}
