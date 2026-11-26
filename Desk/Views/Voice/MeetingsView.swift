import SwiftUI

/// Meetings: every recorded transcript, the list on the left and the open one on the right.
/// Like projects, they're always mine and never travel to a partner.
struct MeetingsPage: View {
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Environment(VoiceController.self) private var voice
    @State private var confirmDelete: MeetingRecord?
    @State private var copied = false

    var body: some View {
        let _ = store.revision
        let meetings = store.meetingRecords()
        let selected = meetings.first { $0.id == appState.selectedMeetingID } ?? meetings.first
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(showsNavigation: false) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("Meetings")
                        .font(Theme.weekHeading)
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    if !meetings.isEmpty {
                        Text("\(meetings.count) transcript\(meetings.count == 1 ? "" : "s")")
                            .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                    }
                    if VoiceController.isSupported {
                        Button {
                            voice.isRecordingMeeting ? voice.stopMeeting() : voice.startMeeting()
                        } label: {
                            Label(voice.isRecordingMeeting ? "Stop & Save" : "Record a Meeting",
                                  systemImage: voice.isRecordingMeeting ? "stop.circle.fill" : "record.circle")
                        }
                        .buttonStyle(QuietButtonStyle(prominent: !voice.isRecordingMeeting))
                        .disabled(voice.isDictating)
                        .accessibilityIdentifier("meetings.record")
                    }
                }
            }
            Group {
                if meetings.isEmpty {
                    ContentUnavailableView("No transcripts yet",
                                           systemImage: "waveform",
                                           description: Text("Press Record a Meeting, or open a meeting on your timeline and press Record & transcribe. Your microphone and the call's audio are transcribed on this Mac."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        List(meetings, selection: Binding(get: { selected?.id }, set: { appState.selectedMeetingID = $0 })) { m in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.title.isEmpty ? "Untitled meeting" : m.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text("\(m.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(max(m.durationMinutes, 1)) min")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .tag(m.id)
                        }
                        .scrollContentBackground(.hidden)
                        .frame(width: Theme.sidebarWidth)
                        Hairline(vertical: true)
                        if let m = selected { detail(m) }
                    }
                }
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, Theme.pageBottom)
        }
        .alert("Delete this transcript?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
               presenting: confirmDelete) { m in
            Button("Delete", role: .destructive) { store.deleteMeeting(m.id) }
            Button("Cancel", role: .cancel) {}
        } message: { m in
            Text("“\(m.title)” will be removed from Desk. This can't be undone.")
        }
    }

    private func detail(_ m: MeetingRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Title", text: Binding(get: { m.title }, set: { store.renameMeeting(m.id, to: $0) }))
                .textFieldStyle(.plain)
                .font(.system(size: 20, weight: .regular, design: .serif))
            Text("\(m.startedAt.formatted(date: .complete, time: .shortened)) – \(m.endedAt.formatted(date: .omitted, time: .shortened))")
                .font(Theme.caption).foregroundStyle(Theme.inkMuted)
            ScrollView {
                Text(m.transcript)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            }
            HStack {
                Button(role: .destructive) { confirmDelete = m } label: { Text("Delete…") }
                    .buttonStyle(QuietButtonStyle())
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(m.transcript, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                }
                .buttonStyle(QuietButtonStyle())
                Button("Send to Claude") {
                    let text = "Here is the transcript of my meeting “\(m.title)” on \(m.startedAt.formatted(date: .abbreviated, time: .shortened)):\n\n\(m.transcript)"
                    Task { await voice.deliverToClaude(text) }
                }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .help("Opens Claude with the transcript in the message box")
            }
        }
        .padding(Theme.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Record / transcript controls inside a calendar event's popover.
struct MeetingRecordingControls: View {
    let event: ExternalEvent
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Environment(VoiceController.self) private var voice

    var body: some View {
        let _ = store.revision
        let notes = store.meetingRecords(forEvent: event.eventIdentifier, on: event.date)
        let canRecord = VoiceController.isSupported && event.date == appState.today && !event.isAllDay
        if canRecord || !notes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(notes) { n in
                    Button {
                        appState.showMeetings(selecting: n.id)
                    } label: {
                        Label("Transcript · \(n.startedAt.formatted(date: .omitted, time: .shortened)) · \(max(n.durationMinutes, 1)) min",
                              systemImage: "text.quote")
                    }
                    .buttonStyle(.plain)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.accent)
                }
                if canRecord {
                    if voice.isRecordingMeeting {
                        Button { voice.stopMeeting() } label: { Label("Stop & save transcript", systemImage: "stop.circle.fill") }
                            .buttonStyle(QuietButtonStyle(prominent: true))
                    } else {
                        Button { voice.startMeeting(event) } label: { Label("Record & transcribe", systemImage: "record.circle") }
                            .buttonStyle(QuietButtonStyle())
                            .disabled(voice.phase != .idle)
                            .help("Transcribes your microphone and the call's audio on this Mac, and saves it on this meeting")
                            .accessibilityIdentifier("external.record")
                    }
                }
            }
        }
    }
}
