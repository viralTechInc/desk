import Testing
import Foundation
import AVFoundation
import AppKit
@testable import Desk

@Suite("Voice", .serialized)
@MainActor
struct VoiceTests {
    let cal = TestSupport.calendar()

    // MARK: Transcript formatting

    @Test func turnsAreChronologicalAndJoinSameSpeaker() {
        let segments = [
            TranscriptSegment(speaker: .them, start: 3, end: 5, text: "Hi, can you hear me?"),
            TranscriptSegment(speaker: .me, start: 0, end: 2, text: " Hello "),
            TranscriptSegment(speaker: .me, start: 6, end: 8, text: "Yes."),
            TranscriptSegment(speaker: .me, start: 9, end: 10, text: "Loud and clear."),
            TranscriptSegment(speaker: .them, start: 75, end: 80, text: "Great, let's start."),
            TranscriptSegment(speaker: .them, start: 81, end: 82, text: "   "),
        ]
        let turns = TranscriptFormatter.turns(segments)
        #expect(turns.map(\.speaker) == [.me, .them, .me, .them])
        #expect(turns[2].text == "Yes. Loud and clear.")
        #expect(TranscriptFormatter.text(segments) == """
            [0:00] Me: Hello

            [0:03] Them: Hi, can you hear me?

            [0:06] Me: Yes. Loud and clear.

            [1:15] Them: Great, let's start.
            """)
    }

    @Test func oneVoiceDropsTheLabels() {
        let segments = [
            TranscriptSegment(speaker: .me, start: 0, end: 2, text: "Notes for the call."),
            TranscriptSegment(speaker: .me, start: 30, end: 31, text: "Second thought."),
        ]
        #expect(TranscriptFormatter.text(segments) == "[0:00] Notes for the call.\n\n[0:30] Second thought.")
        #expect(TranscriptFormatter.text([]) == "")
    }

    @Test func clockAndDictationJoining() {
        #expect(TranscriptFormatter.clock(7.9) == "0:07")
        #expect(TranscriptFormatter.clock(750) == "12:30")
        #expect(TranscriptFormatter.clock(3725) == "1:02:05")
        #expect(TranscriptFormatter.joinDictation(["  Bonjour", "", "Claude ", " \n"]) == "Bonjour Claude")
    }

    @Test func bothCommandKeysMakeTheChord() {
        let cmd = NSEvent.ModifierFlags.command.rawValue
        let left = CommandChordMonitor.leftCommand, right = CommandChordMonitor.rightCommand
        #expect(CommandChordMonitor.isChord(cmd | left | right))
        #expect(!CommandChordMonitor.isChord(cmd | left))
        #expect(!CommandChordMonitor.isChord(cmd | right))
        #expect(!CommandChordMonitor.isChord(cmd | left | right | NSEvent.ModifierFlags.shift.rawValue))
        #expect(!CommandChordMonitor.isChord(0))
    }

    @Test func dictationDefaultsToBothCommandsAndWhereTyping() {
        let suite = "desk.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.dictationTrigger == .bothCommands)
        #expect(settings.dictationDestination == .whereTyping)
        settings.dictationTrigger = .controlOptionD
        settings.dictationDestination = .claude
        let again = AppSettings(defaults: defaults)
        #expect(again.dictationTrigger == .controlOptionD)
        #expect(again.dictationDestination == .claude)
    }

    @Test func meetingLanguageStartsOnDictationsAndAudioIsKeptByDefault() {
        let suite = "desk.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(VoiceLanguage.englishCA.rawValue, forKey: AppSettings.Keys.voiceLanguage)
        let settings = AppSettings(defaults: defaults)
        #expect(settings.meetingLanguage == .englishCA)
        #expect(settings.keepMeetingAudio)
        settings.meetingLanguage = .frenchCA
        settings.keepMeetingAudio = false
        let again = AppSettings(defaults: defaults)
        #expect(again.meetingLanguage == .frenchCA)
        #expect(again.voiceLanguage == .englishCA) // dictation keeps its own
        #expect(!again.keepMeetingAudio)
    }

    @Test func languagesHaveEnglishNamesForTheCopilot() {
        #expect(VoiceLanguage.frenchCA.englishName == "French")
        #expect(VoiceLanguage.frenchFR.englishName == "French")
        #expect(!VoiceLanguage.frenchCA.isEnglish)
        #expect(VoiceLanguage.englishUS.isEnglish)
    }

    @Test func keptAudioIsFiledByMeeting() throws {
        let recording = UUID(), meeting = UUID()
        defer { MeetingAudio.delete(recording); MeetingAudio.delete(meeting) }
        let folder = MeetingAudio.folder(for: recording)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: MeetingAudio.file(.them, in: folder))
        #expect(MeetingAudio.hasAudio(recording))
        MeetingAudio.adopt(recording: recording, as: meeting)
        #expect(!MeetingAudio.hasAudio(recording))
        #expect(MeetingAudio.tracks(for: meeting).map { $0.speaker } == [.them])
        #expect(MeetingAudio.size(of: meeting) == 3)
        MeetingAudio.delete(meeting)
        #expect(!MeetingAudio.hasAudio(meeting))
    }

    // MARK: Storage

    @Test func meetingsAreSavedLinkedAndDeleted() throws {
        let store = try TestSupport.store()
        let start = cal.date(TestSupport.d(2026, 11, 17), minutesFromMidnight: 14 * 60)
        let saved = store.addMeeting(title: "  Weekly sync ", eventIdentifier: "EV1", startedAt: start,
                                     endedAt: start.addingTimeInterval(1800), transcript: "[0:00] Hello")
        store.addMeeting(title: "Ad-hoc", eventIdentifier: nil, startedAt: start.addingTimeInterval(3600),
                         endedAt: start.addingTimeInterval(3700), transcript: "[0:00] Quick note")
        #expect(saved.title == "Weekly sync")
        #expect(saved.date == TestSupport.d(2026, 11, 17))
        #expect(saved.durationMinutes == 30)

        let reopened = PlannerStore(container: store.container, calendar: cal)
        #expect(reopened.meetingRecords().map(\.title) == ["Ad-hoc", "Weekly sync"])
        #expect(reopened.meetingRecords(forEvent: "EV1", on: TestSupport.d(2026, 11, 17)).map(\.id) == [saved.id])
        #expect(reopened.meetingRecords(forEvent: "EV1", on: TestSupport.d(2026, 11, 18)).isEmpty)

        reopened.renameMeeting(saved.id, to: "Sync with Émilie")
        reopened.flush()
        #expect(reopened.meetingRecords(forEvent: "EV1", on: TestSupport.d(2026, 11, 17)).first?.title == "Sync with Émilie")
        reopened.deleteMeeting(saved.id)
        #expect(reopened.meetingRecords().map(\.title) == ["Ad-hoc"])
    }

    @Test func meetingsTravelInBackupsButNeverInTheShare() throws {
        let store = try TestSupport.store()
        let start = cal.date(TestSupport.d(2026, 11, 17), minutesFromMidnight: 9 * 60)
        store.addMeeting(title: "Client call", eventIdentifier: "EV2", startedAt: start, endedAt: start.addingTimeInterval(600),
                         transcript: "[0:00] Me: Hi\n\n[0:02] Them: Hello")

        let data = try store.exportBackup()
        let doc = try PlannerStore.decodeBackup(data)
        #expect(doc.meetings.map(\.title) == ["Client call"])
        #expect(doc.summary.contains("1 meeting transcript"))
        let other = try TestSupport.store()
        try other.importBackup(doc)
        #expect(other.meetingRecords().first?.transcript == "[0:00] Me: Hi\n\n[0:02] Them: Hello")

        // Backups written before transcripts existed still read.
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json["meetings"] = nil
        let old = try PlannerStore.decodeBackup(JSONSerialization.data(withJSONObject: json))
        #expect(old.meetings.isEmpty)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("desk-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "desk.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sharing = SharingService(store: store, defaults: defaults, folderOverride: folder)
        sharing.displayName = "Alex"
        sharing.publishNow()
        let shared = try BackupDocument.decoder().decode(SharedDeskFile.self,
                                                         from: Data(contentsOf: folder.appendingPathComponent("alex.desk.json")))
        #expect(shared.document.meetings.isEmpty)
        let raw = try String(contentsOf: folder.appendingPathComponent("alex.desk.json"), encoding: .utf8)
        #expect(!raw.contains("Client call"))
    }

    // MARK: On-device transcription, end to end

    /// Speaks a sentence with the system voice, feeds it through the same converter and
    /// analyzer the microphone uses, and checks the words come back.
    @Test(.enabled(if: VoiceController.isSupported), .timeLimit(.minutes(3)))
    func liveTranscriberHearsSynthesizedSpeech() async throws {
        guard #available(macOS 26, *) else { return }
        let buffers = await SpeechFixture.render("The quarterly budget meeting starts at nine tomorrow morning.")
        try #require(!buffers.isEmpty, "The system voice produced no audio")

        let transcriber = try await LiveTranscriber.make(locale: Locale(identifier: "en-US"))
        let collected = Collected()
        try await transcriber.start { event in
            if case .final(let text, _, _) = event { collected.add(text) }
        }
        for b in buffers { transcriber.append(b.buffer) }
        // A little silence so the last words settle.
        if let format = buffers.first?.buffer.format, let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate)) {
            silence.frameLength = silence.frameCapacity
            transcriber.append(silence)
        }
        await transcriber.finish()
        let heard = collected.text.lowercased()
        #expect(heard.contains("budget"), "Heard: \(heard)")
        #expect(heard.contains("meeting"), "Heard: \(heard)")
    }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [String] = []
    func add(_ s: String) { lock.withLock { parts.append(s) } }
    var text: String { lock.withLock { parts.joined(separator: " ") } }
}

/// Audio from the system's speech synthesizer, as PCM buffers.
private struct SendableBuffer: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

@MainActor
private enum SpeechFixture {
    static let synthesizer = AVSpeechSynthesizer()

    static func render(_ text: String) async -> [SendableBuffer] {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        return await withCheckedContinuation { continuation in
            let box = BufferBox()
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    box.finish(continuation)
                } else if let copy = pcm.copy() as? AVAudioPCMBuffer {
                    box.append(copy)
                }
            }
        }
    }
}

private final class BufferBox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers: [SendableBuffer] = []
    private var done = false
    func append(_ b: AVAudioPCMBuffer) { lock.withLock { buffers.append(SendableBuffer(buffer: b)) } }
    func finish(_ c: CheckedContinuation<[SendableBuffer], Never>) {
        let out: [SendableBuffer]? = lock.withLock {
            guard !done else { return nil }
            done = true
            return buffers
        }
        if let out { c.resume(returning: out) }
    }
}
