import SwiftUI

/// Before a recording starts: what the meeting is about, the language it's held in, and
/// whether the AI copilot listens along (with questions and instructions written ahead of time) or it's just recorded.
struct MeetingSetupSheet: View {
    @Environment(VoiceController.self) private var voice
    @Environment(\.dismiss) private var dismiss
    @State var plan: MeetingPlan
    @FocusState private var focus: Field?

    private enum Field { case title, about, asks }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New meeting")
                .font(Theme.weekHeading)
                .foregroundStyle(Theme.ink)

            field("Title") {
                TextField("Call with…", text: $plan.title)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .title)
                    .accessibilityIdentifier("meetingSetup.title")
            }

            field("What is this meeting about?") {
                editor($plan.about, placeholder: "Who's in it, what you want out of it, anything the notes should know.", height: 72)
                    .focused($focus, equals: .about)
                    .accessibilityIdentifier("meetingSetup.about")
            }

            field("Language spoken") {
                Picker("Language spoken", selection: $plan.language) {
                    ForEach(VoiceLanguage.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("meetingSetup.language")
            }

            Picker("Mode", selection: $plan.mode) {
                ForEach(MeetingMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("meetingSetup.mode")

            if plan.mode == .copilot {
                field("Ask or tell the copilot ahead of time") {
                    editor($plan.asks, placeholder: "One per line, for example:\nTell me if they mention pricing\nWhat budget do they have?\nRemind me to ask about the timeline", height: 92)
                        .focused($focus, equals: .asks)
                        .accessibilityIdentifier("meetingSetup.asks")
                }
                copilotFootnote
            } else {
                Text("Your microphone and the call's audio are transcribed on this Mac, in the language above. Nothing is sent anywhere.")
                    .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("Saved in Projects › Meetings")
                    .font(Theme.caption).foregroundStyle(Theme.inkFaint)
                Spacer()
                Button("Cancel") { voice.meetingPlan = nil; dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    voice.startMeeting(plan)
                    dismiss()
                } label: {
                    Label("Start recording", systemImage: "record.circle")
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("meetingSetup.start")
            }
        }
        .padding(Theme.padding)
        .frame(width: 520)
        .onAppear { focus = plan.title.isEmpty ? .title : .about }
    }

    @ViewBuilder private var copilotFootnote: some View {
        if let model = voice.copilotModelName {
            Text("While you talk, the transcript goes to \(model), the model chosen on the Chat page. It speaks up when something you asked about comes up, and you can type to it during the meeting.")
                .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Label("No AI model is set up yet. Add one on the Chat page, or the meeting will only be recorded.", systemImage: "exclamationmark.triangle")
                .font(Theme.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Theme.sectionLabel).foregroundStyle(Theme.inkMuted)
            content()
        }
    }

    private func editor(_ text: Binding<String>, placeholder: String, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.inkFaint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            TextEditor(text: text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(.vertical, 4)
        }
        .frame(height: height)
        .background(Theme.surface)
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.hairlineStrong))
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
    }
}
