import SwiftUI

struct ShortcutHelpView: View {
    @Environment(\.dismiss) private var dismiss

    private let groups: [(String, [(String, String)])] = [
        ("Navigate", [
            ("T", "Today"), ("N", "Tomorrow"), ("J  /  K", "Previous / next day, week or month"),
            ("D  /  W  /  M", "Day / Week / Month view"), ("⌘3  /  ⌘4  /  ⌘5", "Projects / Inbox / Meetings"), ("⌘7  /  ⌘8", "To-dos: every list on one board / Memory"), ("⌘9  /  ⌘0", "Screen recap / Suggestions"), ("⌃⌘S", "Show / hide the sidebar"),
        ]),
        ("Write", [
            ("B", "Focus brain dump"), ("P", "Focus first priority"),
            ("Return", "Next priority line (adds one at the end)"),
            ("⇧⌘N  /  ⌥⌘N", "New project / new folder"),
        ] + (TaskExtractor.isAvailable ? [("⌥⌘T", "Find tasks in brain dump")] : [])),
        ("Schedule", [
            ("A", "Add a block"), ("Drag on grid", "Create a block"), ("Drag block", "Move it (across days in Week)"),
            ("Drag bottom edge", "Resize"), ("Click block", "Edit"), ("Right‑click", "Duplicate, skip, delete"),
        ]),
    ] + (VoiceController.isSupported ? [
        ("Voice", [
            ("⌘ + ⌘", "Both ⌘ keys, from any app: talk, press again (or hold, let go) and it's pasted where you type"),
            ("Esc", "While listening: cancel"),
            ("⌥⇧⌘R", "Record a meeting / stop and save"),
        ]),
    ] : []) + [
        ("General", [
            ("Esc", "Close popover / deselect"), ("⌘Z  /  ⇧⌘Z", "Undo / redo"),
            ("⌘C  /  ⌘V", "Copy / paste the selected block"), ("⇧⌘R", "Weekly review"), ("⌥⌘R", "Check for new mail"),
            ("⇧⌘L", "Light / dark"), ("⇧⌘P", "My desk / partner’s desk"), ("⇧⌘E", "Export backup"), ("⌘,", "Settings"), ("?", "This help"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Keyboard shortcuts").font(.system(size: 18, weight: .medium, design: .serif)).foregroundStyle(Theme.ink)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(QuietButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
            }
            Text("Letter shortcuts work whenever you're not typing in a text field. While typing, letters are just letters.")
                .font(Theme.caption)
                .foregroundStyle(Theme.inkMuted)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)], alignment: .leading, spacing: 20) {
                ForEach(groups, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(text: group.0)
                        ForEach(group.1, id: \.0) { key, action in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(key)
                                    .font(.system(size: 12, weight: .medium).monospaced())
                                    .foregroundStyle(Theme.ink)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Theme.hairline.opacity(0.8)))
                                    .frame(minWidth: 96, alignment: .leading)
                                Text(action).font(Theme.caption).foregroundStyle(Theme.inkMuted)
                            }
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 600)
        .background(Theme.surface)
    }
}
