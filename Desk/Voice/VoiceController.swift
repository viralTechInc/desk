import AppKit
import Observation
import Speech

/// One audio stream being turned into text (lets the controller hold transcribers without
/// tying the whole class to macOS 26).
protocol SpeechStream: AnyObject, Sendable {
    func append(_ buffer: AVAudioPCMBuffer)
    func finish() async
    func cancel() async
}

@available(macOS 26, *)
extension LiveTranscriber: SpeechStream {}

/// Desk's voice features:
/// - **Dictation**: both ⌘ keys (or ⌃⌥D) from any app start on-device dictation; press again,
///   or hold and let go, and the words are pasted into the text box you're typing in (or the
///   Claude app, per Settings). The mic button in Desk always sends to Claude.
/// - **Meeting recording**: the microphone ("Me") and the Mac's audio ("Them") transcribed
///   side by side, saved as a transcript on the calendar event happening now and filed in
///   Projects › Meetings. Before it starts I say what the meeting is about and choose a plain
///   recording or one with the AI copilot (`MeetingCopilot`) listening along.
@MainActor
@Observable
final class VoiceController {
    enum Phase: Equatable {
        case idle
        case preparingDictation, dictating
        case preparingMeeting, recording
        case finishing
    }

    struct Notice: Equatable {
        enum Kind { case info, success, warning }
        var text: String
        var kind: Kind = .info
        /// A transcript the notice can open.
        var meetingID: UUID?
        /// A way to fix what the notice is about.
        var fix: Fix?
    }

    /// Buttons a notice can carry when a permission is missing.
    enum Fix: Equatable {
        case openMicrophoneSettings, openSystemAudioSettings, reopenDesk

        var label: String {
            switch self {
            case .openMicrophoneSettings, .openSystemAudioSettings: "Open Settings"
            case .reopenDesk: "Reopen Desk"
            }
        }
    }

    private(set) var phase: Phase = .idle { didSet { updateHUD() } }
    /// Dictation: the words that won't change any more, then the ones still settling.
    private(set) var dictatedText = ""
    private(set) var partialText = ""
    /// Meeting: what's been said so far and by whom, plus each side's unsettled words.
    private(set) var meetingTitle = ""
    private(set) var meetingStartedAt: Date?
    private(set) var meetingSegments: [TranscriptSegment] = []
    private(set) var meetingPartial: [Speaker: String] = [:]
    /// Set when the Mac's audio couldn't be recorded, so only the microphone is.
    private(set) var micOnlyReason: String?
    /// The Mac's audio wasn't recorded because Screen & System Audio Recording isn't allowed
    /// for this running copy of Desk.
    private(set) var micOnlyNeedsPermission = false
    private(set) var notice: Notice? { didSet { updateHUD() } }
    /// The "new meeting" sheet's draft; set to show the sheet.
    var meetingPlan: MeetingPlan?
    /// What the meeting being recorded is about.
    private(set) var meetingAbout = ""
    /// The AI listening along, when the meeting was started with it.
    private(set) var copilot: MeetingCopilot?
    /// The language the meeting being recorded is transcribed in.
    private(set) var meetingLanguage: VoiceLanguage = .system
    /// Meetings being transcribed again from their kept audio right now.
    private(set) var retranscribing: Set<UUID> = []
    /// Action items found in a meeting and not yet added, by meeting. Kept while Desk runs.
    var actionItems: [UUID: MeetingActions.Phase] = [:]
    /// The model the copilot uses (the Chat page's choice); nil when none is set up.
    @ObservationIgnored var copilotProvider: (@MainActor () -> (any ModelProvider)?)?

    var isDictating: Bool { phase == .preparingDictation || phase == .dictating }
    var isRecordingMeeting: Bool { phase == .preparingMeeting || phase == .recording }

    /// The dictation keys, for hints ("⌘+⌘"); empty when they're off.
    var shortcutDisplay: String { settings.dictationTrigger.display }
    /// Where the words being dictated right now will go.
    private(set) var sendsToClaude = true

    @ObservationIgnored private let store: PlannerStore
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let appState: AppState
    @ObservationIgnored private let calendarService: CalendarService
    @ObservationIgnored private let dictateKey = GlobalHotKey(.dictate)
    @ObservationIgnored private let escapeKey = GlobalHotKey(.escape)
    @ObservationIgnored private let commandChord = CommandChordMonitor()
    /// The app that was in front when dictation started (where the words get pasted).
    @ObservationIgnored private var pasteTarget: NSRunningApplication?
    @ObservationIgnored private var trustPoll: Task<Void, Never>?
    @ObservationIgnored private lazy var hud = VoiceHUDPanel(voice: self)
    @ObservationIgnored private var mic: MicrophoneCapture?
    @ObservationIgnored private var systemAudio: SystemAudioCapture?
    @ObservationIgnored private var streams: [Speaker: any SpeechStream] = [:]
    @ObservationIgnored private var eventTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var meetingEventID: String?
    /// The folder the meeting's audio is being written to (renamed to the meeting's id once
    /// it's saved), and the two files' writers.
    @ObservationIgnored private var recordingID: UUID?
    @ObservationIgnored private var audioWriters: [Speaker: AudioTrackWriter] = [:]
    @ObservationIgnored private var keyDownAt: Date?
    @ObservationIgnored private var startedByThisPress = false
    /// A stop asked for while still starting up; applied once the microphone is live.
    @ObservationIgnored private var pendingStop: Bool?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    init(store: PlannerStore, settings: AppSettings, appState: AppState, calendarService: CalendarService) {
        self.store = store
        self.settings = settings
        self.appState = appState
        self.calendarService = calendarService
        dictateKey.onPress = { [weak self] in self?.shortcutPressed() }
        dictateKey.onRelease = { [weak self] in self?.shortcutReleased() }
        commandChord.onPress = { [weak self] in self?.shortcutPressed() }
        commandChord.onRelease = { [weak self] in self?.shortcutReleased() }
        escapeKey.onPress = { [weak self] in self?.cancel() }
    }

    /// On-device transcription is there (macOS 26+, with a speech model for some language).
    nonisolated static var isSupported: Bool {
        if #available(macOS 26, *) { return SpeechTranscriber.isAvailable }
        return false
    }

    /// Turns on the dictation keys chosen in Settings (and only those). Returns false when
    /// ⌃⌥D is already taken by another app.
    @discardableResult
    func applyShortcutSetting() -> Bool {
        dictateKey.unregister()
        commandChord.uninstall()
        trustPoll?.cancel()
        guard Self.isSupported else { return true }
        switch settings.dictationTrigger {
        case .off: return true
        case .controlOptionD: return dictateKey.register()
        case .bothCommands:
            commandChord.install()
            // Keys typed in other apps only reach Desk once Accessibility is allowed; reinstall
            // the monitor the moment it is, so no relaunch is needed.
            if !ClaudeHandoff.canAutoPaste {
                trustPoll = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        if ClaudeHandoff.canAutoPaste { self?.commandChord.install(); return }
                    }
                }
            }
            return true
        }
    }

    var shortcutIsActive: Bool {
        switch settings.dictationTrigger {
        case .off: false
        case .controlOptionD: dictateKey.isRegistered
        case .bothCommands: commandChord.isInstalled
        }
    }

    // MARK: Talk to Claude

    /// The mic button and the menu: talk, and it goes to Claude.
    func toggleDictation() { toggleDictation(viaShortcut: false) }

    private func toggleDictation(viaShortcut: Bool) {
        switch phase {
        case .idle:
            sendsToClaude = !viaShortcut || settings.dictationDestination == .claude
            pasteTarget = sendsToClaude ? nil : NSWorkspace.shared.frontmostApplication
            startDictation()
        case .preparingDictation, .dictating: finishDictation(send: true)
        case .preparingMeeting, .recording: show(Notice(text: "Stop the meeting recording before talking to Claude.", kind: .warning))
        case .finishing: break
        }
    }

    private func startDictation() {
        guard phase == .idle else { return }
        dictatedText = ""
        partialText = ""
        pendingStop = nil
        notice = nil
        phase = .preparingDictation
        escapeKey.register()
        Task {
            do {
                guard await MicrophoneCapture.requestAccess() else { throw VoiceError.microphoneDenied }
                let stream = try await startStream(for: .me) { event in self.handleDictation(event) }
                guard phase == .preparingDictation else { await stream.cancel(); return }
                let mic = MicrophoneCapture()
                try mic.start { buffer in stream.append(buffer) }
                self.mic = mic
                phase = .dictating
                if let send = pendingStop { finishDictation(send: send) }
            } catch {
                await tearDown()
                phase = .idle
                show(Notice(text: error.localizedDescription, kind: .warning,
                            fix: Self.fix(for: error)))
            }
        }
    }

    /// Stops listening; with `send`, the words go where they were headed.
    func finishDictation(send: Bool) {
        if phase == .preparingDictation { pendingStop = send; if !send { cancelStartup() }; return }
        guard phase == .dictating else { return }
        phase = .finishing
        Task {
            mic?.stop()
            await streams[.me]?.finish()
            await drainEvents()
            let text = TranscriptFormatter.joinDictation([dictatedText, partialText])
            await tearDown()
            dictatedText = ""
            partialText = ""
            phase = .idle
            guard send else { return }
            guard !text.isEmpty else { show(Notice(text: "Didn't catch anything.", kind: .info)); return }
            if sendsToClaude {
                await deliverToClaude(text)
            } else {
                await pasteWhereTyping(text)
            }
        }
    }

    private func pasteWhereTyping(_ text: String) async {
        let target = pasteTarget
        pasteTarget = nil
        switch await ClaudeHandoff.pasteWhereTyping(text, in: target) {
        case .pasted: show(Notice(text: "Pasted.", kind: .success))
        case .copied, .noClaude:
            show(Notice(text: ClaudeHandoff.canAutoPaste
                        ? "Copied. Click into a text box and press ⌘V."
                        : "Copied. Press ⌘V to paste (or let Desk paste for you in Settings → Voice).", kind: .info))
        }
    }

    /// Sends text to the Claude app and says how it went.
    func deliverToClaude(_ text: String) async {
        switch await ClaudeHandoff.deliver(text) {
        case .pasted: show(Notice(text: "Pasted in Claude.", kind: .success))
        case .copied: show(Notice(text: "Copied. Press ⌘V in Claude (or let Desk paste for you in Settings → Voice).", kind: .info))
        case .noClaude: show(Notice(text: "Claude isn't installed. The text is on your clipboard.", kind: .warning))
        }
    }

    private func handleDictation(_ event: TranscriptionEvent) {
        switch event {
        case .partial(let text): partialText = text
        case .final(let text, _, _): dictatedText = TranscriptFormatter.joinDictation([dictatedText, text])
        }
    }

    // MARK: Meetings

    /// Opens the "new meeting" sheet, where I say what the meeting is about and whether the
    /// copilot listens. With no event given, the calendar meeting happening now (if any) is
    /// the one the transcript belongs to.
    func planMeeting(_ event: ExternalEvent? = nil) {
        guard phase == .idle else {
            if isRecordingMeeting { show(Notice(text: "Already recording.", kind: .info)) }
            return
        }
        let event = event ?? currentCalendarMeeting()
        let mode = MeetingMode(rawValue: UserDefaults.standard.string(forKey: Self.lastModeKey) ?? "") ?? .recordOnly
        meetingPlan = MeetingPlan(title: event?.displayTitle ?? "", mode: mode, language: settings.meetingLanguage,
                                  eventIdentifier: event?.eventIdentifier)
        NSApp.activate()
    }

    static let lastModeKey = "voice.meetingMode"

    /// The model the copilot would use, for the sheet ("Claude (claude-opus-5-5)").
    var copilotModelName: String? {
        copilotProvider?().map { "\($0.info.name) (\($0.info.model))" }
    }

    /// Starts recording what the sheet planned.
    func startMeeting(_ plan: MeetingPlan) {
        meetingPlan = nil
        UserDefaults.standard.set(plan.mode.rawValue, forKey: Self.lastModeKey)
        settings.meetingLanguage = plan.language
        let title = plan.title.trimmingCharacters(in: .whitespacesAndNewlines)
        startRecording(eventID: plan.eventIdentifier,
                       title: title.isEmpty ? "Meeting at \(Date().formatted(date: .omitted, time: .shortened))" : title,
                       about: plan.about, language: plan.language, copilotAsks: plan.mode == .copilot ? plan.askList : nil)
    }

    /// Starts a plain recording at once, with no sheet.
    func startMeeting(_ event: ExternalEvent? = nil) {
        let event = event ?? currentCalendarMeeting()
        startRecording(eventID: event?.eventIdentifier,
                       title: event?.displayTitle ?? "Meeting at \(Date().formatted(date: .omitted, time: .shortened))",
                       about: "", language: settings.meetingLanguage, copilotAsks: nil)
    }

    /// Something typed in the copilot column during the meeting.
    func askCopilot(_ text: String) {
        guard let copilot else { return }
        Task { await copilot.ask(text) }
    }

    /// `copilotAsks`: nil for a plain recording; otherwise the copilot listens, starting with these.
    private func startRecording(eventID: String?, title: String, about: String, language: VoiceLanguage, copilotAsks: [String]?) {
        guard phase == .idle else {
            if isRecordingMeeting { show(Notice(text: "Already recording.", kind: .info)) }
            return
        }
        meetingEventID = eventID
        meetingTitle = title
        meetingAbout = about.trimmingCharacters(in: .whitespacesAndNewlines)
        meetingLanguage = language
        copilot?.stop()
        copilot = nil
        if let copilotAsks {
            if let provider = copilotProvider?() {
                copilot = MeetingCopilot(about: meetingAbout, asks: copilotAsks, provider: provider,
                                         language: language.isEnglish ? nil : language.englishName,
                                         transcript: { [weak self] in TranscriptFormatter.text(self?.meetingSegments ?? []) },
                                         elapsed: { [weak self] in Date().timeIntervalSince(self?.meetingStartedAt ?? Date()) })
            }
        }
        let missingModel = copilotAsks != nil && copilot == nil
        meetingSegments = []
        meetingPartial = [:]
        micOnlyReason = nil
        micOnlyNeedsPermission = false
        notice = nil
        audioWriters = [:]
        recordingID = settings.keepMeetingAudio ? UUID() : nil
        phase = .preparingMeeting
        if missingModel {
            show(Notice(text: "Recording without the copilot: no AI model is set up. Add one on the Chat page.", kind: .warning))
        }
        Task {
            do {
                guard await MicrophoneCapture.requestAccess() else { throw VoiceError.microphoneDenied }
                let me = try await startStream(for: .me, locale: language.locale) { event in self.handleMeeting(event, from: .me) }
                if settings.recordSystemAudio { await startSystemAudio(locale: language.locale) }
                guard phase == .preparingMeeting else { await tearDown(); return }
                let mic = MicrophoneCapture()
                let meFile = audioWriter(for: .me)
                try mic.start { buffer in
                    me.append(buffer)
                    meFile?.append(buffer)
                }
                self.mic = mic
                meetingStartedAt = Date()
                phase = .recording
                copilot?.start()
            } catch {
                copilot = nil
                await tearDown()
                phase = .idle
                show(Notice(text: error.localizedDescription, kind: .warning,
                            fix: Self.fix(for: error)))
            }
        }
    }

    private func startSystemAudio(locale: Locale) async {
        do {
            let them = try await startStream(for: .them, locale: locale) { [weak self] event in self?.handleMeeting(event, from: .them) }
            let capture = SystemAudioCapture()
            let themFile = audioWriter(for: .them)
            do {
                try await capture.start { buffer in
                    them.append(buffer)
                    themFile?.append(buffer)
                }
                systemAudio = capture
            } catch {
                await them.cancel()
                streams[.them] = nil
                if let file = audioWriters.removeValue(forKey: .them) {
                    file.close()
                    try? FileManager.default.removeItem(at: file.url)
                }
                if RecordingPermissions.isNotAllowed(error) || !RecordingPermissions.systemAudioAllowed {
                    // Telling people to "start again" sent them in a loop: macOS only applies the
                    // switch when Desk starts, so the copy that's open keeps being refused.
                    micOnlyNeedsPermission = true
                    micOnlyReason = "Recording your microphone only: this copy of Desk can't record the Mac's audio yet. Turn on Desk under System Settings → Privacy & Security → Screen & System Audio Recording. If it's already on, quit and reopen Desk after this meeting: macOS only applies the switch when Desk starts."
                } else {
                    micOnlyReason = "Recording your microphone only: \(error.localizedDescription)"
                }
            }
        } catch {
            micOnlyReason = "Recording your microphone only: \(error.localizedDescription)"
        }
    }

    /// Stops recording and saves the transcript.
    func stopMeeting() {
        if phase == .preparingMeeting { cancelStartup(); return }
        guard phase == .recording else { return }
        phase = .finishing
        copilot?.stop()
        Task {
            mic?.stop()
            await systemAudio?.stop()
            for stream in streams.values { await stream.finish() }
            await drainEvents()
            // Words still settling when the recording stopped are kept too.
            let end = Date().timeIntervalSince(meetingStartedAt ?? Date())
            for (speaker, text) in meetingPartial where !text.isEmpty {
                meetingSegments.append(TranscriptSegment(speaker: speaker, start: end, end: end, text: text))
            }
            let transcript = TranscriptFormatter.text(meetingSegments)
            let startedAt = meetingStartedAt ?? Date()
            let recording = closeAudio()
            await tearDown()
            phase = .idle
            meetingStartedAt = nil
            meetingPartial = [:]
            let copilot = self.copilot
            self.copilot = nil
            guard !transcript.isEmpty else {
                if let recording { MeetingAudio.delete(recording) }
                show(Notice(text: "Nothing was heard, so nothing was saved.", kind: .info))
                return
            }
            let saved = store.addMeeting(title: meetingTitle, eventIdentifier: meetingEventID, startedAt: startedAt,
                                         endedAt: Date(), transcript: transcript, about: meetingAbout, copilotNotes: copilot?.log)
            if let recording { MeetingAudio.adopt(recording: recording, as: saved.id) }
            if micOnlyNeedsPermission && !RecordingPermissions.systemAudioAllowed {
                show(Notice(text: "Transcript saved: \(saved.title), your side only. To record the others next time, turn on Desk in Screen & System Audio Recording, then quit and reopen Desk.",
                            kind: .warning, meetingID: saved.id, fix: .openSystemAudioSettings))
            } else {
                show(Notice(text: "Transcript saved: \(saved.title).", kind: .success, meetingID: saved.id))
            }
            if let copilot {
                await addSummary(from: copilot, to: saved)
                // The copilot already read this meeting; a record-only one is sent nowhere
                // until Find Action Items is pressed.
                findActionItems(in: saved)
            }
        }
    }

    /// The copilot's notes for the saved meeting: its summary, then what it said live.
    private func addSummary(from copilot: MeetingCopilot, to meeting: MeetingRecord) async {
        guard let summary = await copilot.summary(of: meeting.transcript) else { return }
        let live = copilot.log
        store.setMeetingCopilotNotes(meeting.id, to: live.isEmpty ? summary : "\(summary)\n\n———\n\n\(live)")
    }

    /// Asks the model for the meeting's action items, to review on its page. Only the
    /// suggestions change: the transcript and notes are never touched, whatever comes back.
    func findActionItems(in meeting: MeetingRecord, provider: (any ModelProvider)? = nil) {
        guard actionItems[meeting.id] != .finding else { return }
        guard let provider = provider ?? copilotProvider?() else {
            actionItems[meeting.id] = .failed("Choose a model on the Chat page first.")
            return
        }
        actionItems[meeting.id] = .finding
        Task {
            do {
                let found = try await MeetingActions.find(in: meeting, provider: provider, calendar: store.calendar)
                let known = Set(store.tasks(fromMeeting: meeting.id, today: appState.today).map { $0.task.text.lowercased() })
                actionItems[meeting.id] = .found(found.filter { !known.contains($0.text.lowercased()) })
            } catch {
                actionItems[meeting.id] = .failed(error.localizedDescription)
            }
        }
    }

    private func handleMeeting(_ event: TranscriptionEvent, from speaker: Speaker) {
        switch event {
        case .partial(let text): meetingPartial[speaker] = text
        case .final(let text, let start, let end):
            meetingSegments.append(TranscriptSegment(speaker: speaker, start: start, end: end, text: text))
        }
    }

    /// The timed calendar event under the clock right now, preferring one with a call link.
    func currentCalendarMeeting(now: Date = Date()) -> ExternalEvent? {
        let cal = appState.calendar
        let today = cal.today(now: now)
        let minute = cal.minutesFromMidnight(now)
        let candidates = calendarService.events(in: today...today, calendar: cal)
            .filter { !$0.isAllDay && $0.origin == .calendar && $0.startMinutes - 5 <= minute && minute < $0.endMinutes }
        return candidates.first(where: { $0.conference != nil }) ?? candidates.first
    }

    // MARK: Kept audio

    /// The file one side of the meeting is written to, when audio is being kept.
    private func audioWriter(for speaker: Speaker) -> AudioTrackWriter? {
        guard let recordingID else { return nil }
        let writer = AudioTrackWriter(url: MeetingAudio.file(speaker, in: MeetingAudio.folder(for: recordingID)))
        audioWriters[speaker] = writer
        return writer
    }

    /// Finishes the audio files; returns the recording's id when there was one.
    private func closeAudio() -> UUID? {
        audioWriters.values.forEach { $0.close() }
        audioWriters = [:]
        defer { recordingID = nil }
        return recordingID
    }

    /// Transcribes a saved meeting again from its kept audio, in `language`, and replaces its
    /// transcript. When the copilot had written notes, it writes new ones from the new
    /// transcript (the earlier notes are kept below them).
    func retranscribe(_ meeting: MeetingRecord, in language: VoiceLanguage) {
        guard !retranscribing.contains(meeting.id) else { return }
        let tracks = MeetingAudio.tracks(for: meeting.id)
        guard !tracks.isEmpty else {
            show(Notice(text: "This meeting's audio wasn't kept, so it can't be transcribed again.", kind: .warning))
            return
        }
        guard #available(macOS 26, *) else { show(Notice(text: VoiceError.unavailable.localizedDescription, kind: .warning)); return }
        retranscribing.insert(meeting.id)
        Task {
            defer { retranscribing.remove(meeting.id) }
            do {
                var segments: [TranscriptSegment] = []
                for track in tracks {
                    for piece in try await LiveTranscriber.transcribe(file: track.url, locale: language.locale) {
                        segments.append(TranscriptSegment(speaker: track.speaker, start: piece.start, end: piece.end, text: piece.text))
                    }
                }
                let transcript = TranscriptFormatter.text(segments)
                guard !transcript.isEmpty else {
                    show(Notice(text: "No words were found in this meeting's audio in \(language.label).", kind: .warning, meetingID: meeting.id))
                    return
                }
                store.setMeetingTranscript(meeting.id, to: transcript)
                show(Notice(text: "Transcribed again in \(language.label): \(meeting.title).", kind: .success, meetingID: meeting.id))
                if let old = meeting.copilotNotes, !old.isEmpty, let provider = copilotProvider?() {
                    let copilot = MeetingCopilot(about: meeting.about ?? "", asks: [], provider: provider,
                                                 language: language.isEnglish ? nil : language.englishName,
                                                 transcript: { transcript }, elapsed: { 0 })
                    if let summary = await copilot.summary(of: transcript) {
                        store.setMeetingCopilotNotes(meeting.id, to: "\(summary)\n\n———\n\nEarlier notes, from the first transcript:\n\n\(old)")
                    }
                }
            } catch {
                show(Notice(text: error.localizedDescription, kind: .warning, meetingID: meeting.id))
            }
        }
    }

    // MARK: Shared

    /// Esc while dictating, or the HUD's cancel: stop without sending or saving anything.
    func cancel() {
        switch phase {
        case .preparingDictation, .preparingMeeting: cancelStartup()
        case .dictating:
            finishDictation(send: false)
        case .recording, .idle, .finishing: break
        }
    }

    func dismissNotice() { notice = nil }

    /// Brings Desk forward on the Meetings page, where the live transcript and copilot are.
    func showLiveMeeting() {
        appState.show(.meetings)
        NSApp.activate()
    }

    private static func fix(for error: any Error) -> Fix? {
        if case .microphoneDenied? = error as? VoiceError { return .openMicrophoneSettings }
        return nil
    }

    /// The notice's button for a missing permission.
    func applyNoticeFix() {
        guard let fix = notice?.fix else { return }
        notice = nil
        switch fix {
        case .openMicrophoneSettings: RecordingPermissions.openMicrophoneSettings()
        case .openSystemAudioSettings: RecordingPermissions.openSystemAudioSettings()
        case .reopenDesk: RecordingPermissions.reopenDesk()
        }
    }

    func openNoticeMeeting() {
        guard let id = notice?.meetingID else { return }
        notice = nil
        appState.showMeetings(selecting: id)
        NSApp.activate()
    }

    private func cancelStartup() {
        copilot?.stop()
        copilot = nil
        phase = .idle
        Task { await tearDown() }
    }

    /// `locale`: nil for dictation's language (Settings → Voice).
    private func startStream(for speaker: Speaker, locale: Locale? = nil,
                             onEvent: @escaping @MainActor (TranscriptionEvent) -> Void) async throws -> any SpeechStream {
        guard #available(macOS 26, *) else { throw VoiceError.unavailable }
        let transcriber = try await LiveTranscriber.make(locale: locale ?? settings.voiceLanguage.locale)
        let (events, continuation) = AsyncStream<TranscriptionEvent>.makeStream()
        // One consumer per stream keeps the events in order.
        eventTasks.append(Task { @MainActor in
            for await event in events { onEvent(event) }
        })
        try await transcriber.start { event in continuation.yield(event) }
        streams[speaker] = transcriber
        finishers.append { continuation.finish() }
        return transcriber
    }

    @ObservationIgnored private var finishers: [() -> Void] = []

    /// Lets the last events through after the transcribers finished.
    private func drainEvents() async {
        finishers.forEach { $0() }
        finishers = []
        for task in eventTasks { await task.value }
        eventTasks = []
    }

    private func tearDown() async {
        mic?.stop()
        mic = nil
        await systemAudio?.stop()
        systemAudio = nil
        // Audio still open here belongs to a recording that won't be saved.
        if let recording = closeAudio() { MeetingAudio.delete(recording) }
        for stream in streams.values { await stream.cancel() }
        streams = [:]
        finishers.forEach { $0() }
        finishers = []
        eventTasks.forEach { $0.cancel() }
        eventTasks = []
        pendingStop = nil
        escapeKey.unregister()
    }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeTask?.cancel()
        let seconds: Double = notice.fix != nil ? 15 : notice.meetingID != nil || notice.kind == .warning ? 7 : 3.5
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.notice == notice else { return }
            self?.notice = nil
        }
    }

    // MARK: Shortcut (press to start, press again to send; or hold, talk, let go)

    private func shortcutPressed() {
        guard keyDownAt == nil else { return } // key repeat
        keyDownAt = Date()
        startedByThisPress = phase == .idle
        toggleDictation(viaShortcut: true)
    }

    private func shortcutReleased() {
        defer { keyDownAt = nil; startedByThisPress = false }
        guard startedByThisPress, let at = keyDownAt, Date().timeIntervalSince(at) > 0.6 else { return }
        finishDictation(send: true)
    }

    #if DEBUG
    /// Screenshot runs: shows the listening strip with some words, no microphone involved.
    func debugPreviewDictation(_ text: String) {
        let words = text.split(separator: " ")
        dictatedText = words.dropLast(3).joined(separator: " ")
        partialText = words.suffix(3).joined(separator: " ")
        phase = .dictating
    }
    #endif

    private func updateHUD() {
        hud.setVisible(phase != .idle || notice != nil)
    }
}
