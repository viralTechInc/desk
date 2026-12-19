import SwiftUI

/// The Meetings page while recording: what the meeting is about, the live transcript, and,
/// when the copilot listens, its column where I can type to it.
struct MeetingLiveView: View {
    @Environment(VoiceController.self) private var voice

    var body: some View {
        HStack(spacing: 0) {
            transcriptColumn
            if let copilot = voice.copilot {
                Hairline(vertical: true)
                CopilotColumn(copilot: copilot)
                    .frame(width: 360)
            }
        }
    }

    private var transcriptColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(Theme.danger).frame(width: 8, height: 8)
                Text(voice.meetingTitle)
                    .font(.system(size: 20, weight: .regular, design: .serif))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                if let start = voice.meetingStartedAt {
                    TimelineView(.periodic(from: start, by: 1)) { ctx in
                        Text(TranscriptFormatter.clock(ctx.date.timeIntervalSince(start)))
                            .font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.inkMuted)
                    }
                }
                Text(voice.meetingLanguage.label)
                    .font(Theme.caption).foregroundStyle(Theme.inkFaint)
                    .help("The language this meeting is transcribed in")
                Spacer()
                Button { voice.stopMeeting() } label: { Label("Stop & Save", systemImage: "stop.circle.fill") }
                    .buttonStyle(QuietButtonStyle(prominent: true))
                    .disabled(voice.phase != .recording)
            }
            if !voice.meetingAbout.isEmpty {
                Text(voice.meetingAbout)
                    .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            if let reason = voice.micOnlyReason {
                Text(reason).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Hairline()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        let turns = TranscriptFormatter.turns(voice.meetingSegments)
                        if turns.isEmpty && liveWords.isEmpty {
                            Text(voice.phase == .recording ? "Listening…" : "Getting the microphone ready…")
                                .font(.system(size: 14)).foregroundStyle(Theme.inkFaint)
                        }
                        ForEach(Array(turns.enumerated()), id: \.offset) { _, turn in
                            turnRow(speaker: turn.speaker, at: turn.start, text: turn.text)
                        }
                        ForEach(liveWords, id: \.speaker) { live in
                            turnRow(speaker: live.speaker, at: nil, text: live.text).opacity(0.55)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }
                .onChange(of: voice.meetingSegments.count) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: liveWords) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .padding(Theme.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private struct LiveWords: Equatable {
        var speaker: Speaker
        var text: String
    }

    /// Words still settling, per speaker.
    private var liveWords: [LiveWords] {
        [Speaker.me, .them].compactMap { s in
            guard let t = voice.meetingPartial[s], !t.isEmpty else { return nil }
            return LiveWords(speaker: s, text: t)
        }
    }

    private func turnRow(speaker: Speaker, at: Double?, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(speaker.label)
                .font(Theme.sectionLabel)
                .foregroundStyle(speaker == .me ? Theme.accent : Theme.inkMuted)
                .frame(width: 38, alignment: .leading)
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let at {
                Text(TranscriptFormatter.clock(at)).font(Theme.gutter).foregroundStyle(Theme.inkFaint)
            }
        }
    }
}

/// The copilot's side of the live meeting: what it noticed, its answers, and a box to type to it.
struct CopilotColumn: View {
    let copilot: MeetingCopilot
    @Environment(VoiceController.self) private var voice
    @State private var draft = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(Theme.accent)
                Text("Copilot").font(Theme.toolbar).foregroundStyle(Theme.ink)
                Spacer()
                if copilot.isThinking { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Hairline()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !copilot.asks.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("WATCHING FOR").font(Theme.sectionLabel).foregroundStyle(Theme.inkFaint)
                                ForEach(Array(copilot.asks.enumerated()), id: \.offset) { _, ask in
                                    Text("• \(ask)").font(Theme.caption).foregroundStyle(Theme.inkMuted)
                                }
                            }
                            .padding(.bottom, 4)
                        }
                        if copilot.lines.isEmpty {
                            Text("It reads the conversation as it goes and speaks up when something you asked about comes up. Type below to ask it anything.")
                                .font(Theme.caption).foregroundStyle(Theme.inkFaint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(copilot.lines) { line in row(line).id(line.id) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
                .onChange(of: copilot.lines.count) {
                    if let last = copilot.lines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            Hairline()
            HStack(spacing: 8) {
                TextField("Ask the copilot…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...4)
                    .focused($typing)
                    .onSubmit(send)
                    .accessibilityIdentifier("copilot.input")
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 18)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(draft.trimmingCharacters(in: .whitespaces).isEmpty ? Theme.inkFaint : Theme.accent)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(12)
        }
        .background(Theme.surfaceRaised)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        voice.askCopilot(text)
        typing = true
    }

    @ViewBuilder private func row(_ line: CopilotLine) -> some View {
        switch line.kind {
        case .mine:
            HStack {
                Spacer(minLength: 40)
                Text(line.text)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.selection))
                    .textSelection(.enabled)
            }
        case .answer:
            Text(line.text).font(.system(size: 13)).foregroundStyle(Theme.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .heads:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "bell.fill").font(.system(size: 10)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.text).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(TranscriptFormatter.clock(line.at)).font(Theme.gutter).foregroundStyle(Theme.inkFaint)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.08)))
        case .error:
            Label(line.text, systemImage: "exclamationmark.triangle")
                .font(Theme.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
