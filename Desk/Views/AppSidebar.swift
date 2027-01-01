import SwiftUI

/// The navigation column on the left of every page:
///
///     TIME BLOCK
///       Day
///       Week
///       Month
///     To-dos
///     Projects
///     Inbox
///     Meetings
///     Memory
///     Chat
///     Screen recap
///     Suggestions
///
/// Hidden and shown with ⌃⌘S (View ▸ Hide Sidebar); the choice is remembered.
struct AppSidebar: View {
    static let visibleKey = "sidebar.visible"

    static func toggle() {
        let current = UserDefaults.standard.object(forKey: visibleKey) as? Bool ?? true
        withAnimation(.easeInOut(duration: 0.2)) { UserDefaults.standard.set(!current, forKey: visibleKey) }
    }

    @Environment(AppState.self) private var appState
    @Environment(MailStore.self) private var mail
    @Environment(PlannerStore.self) private var store
    @Environment(VoiceController.self) private var voice
    @Environment(ScreenRecorder.self) private var screen
    @Environment(NudgeCenter.self) private var nudges

    var body: some View {
        let _ = store.revision
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel(text: "Time block")
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            item(.day, indent: true)
            item(.week, indent: true)
            item(.month, indent: true)
            Spacer().frame(height: 14)
            item(.board)
            item(.projects)
            item(.inbox, badge: mail.hasAccounts && !mail.messages.isEmpty ? "\(mail.messages.count)" : nil)
            item(.meetings, recording: voice.isRecordingMeeting)
            item(.memory)
            item(.chat)
            item(.recap, recording: screen.status == .recording)
            item(.nudges, badge: nudges.current == nil ? nil : "\(nudges.waiting.count)")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, Theme.headerTop + 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.canvas)
        .overlay(alignment: .trailing) { Hairline(vertical: true) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
        .accessibilityIdentifier("sidebar")
    }

    private func item(_ mode: ViewMode, indent: Bool = false, badge: String? = nil, recording: Bool = false) -> some View {
        let on = appState.viewMode == mode
        return Button { appState.show(mode) } label: {
            HStack(spacing: 9) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 13, weight: on ? .semibold : .regular))
                    .frame(width: 18)
                    .foregroundStyle(on ? Theme.accent : Theme.inkMuted)
                Text(mode.label)
                    .font(.system(size: 13.5, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Theme.ink : Theme.ink.opacity(0.85))
                    .lineLimit(1)
                // The row's own spacing is gap enough; “Suggestions” with a count just fits.
                Spacer(minLength: 0)
                if recording {
                    Circle().fill(Theme.danger).frame(width: 7, height: 7)
                        .accessibilityLabel("Recording")
                } else if let badge {
                    Text(badge)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.inkMuted)
                }
            }
            .padding(.leading, indent ? 18 : 8)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(on ? Theme.selection : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help(for: mode))
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityIdentifier("sidebar.\(mode.rawValue)")
    }

    private func help(for mode: ViewMode) -> String {
        switch mode {
        case .day: "Day (D or ⌘1)"
        case .week: "Week (W or ⌘2)"
        case .month: "Month (M or ⇧⌘M)"
        case .board: "Every to-do on one board (⌘7)"
        case .projects: "Projects (⌘3)"
        case .inbox: "Inbox (⌘4)"
        case .meetings: "Meeting transcripts (⌘5)"
        case .memory: "What Desk knows about you (⌘8)"
        case .chat: "Chat with a model about what you pick (⌘6)"
        case .recap: "Where the day on your Mac went (⌘9)"
        case .nudges: "What Desk thinks you may have missed (⌘0)"
        }
    }
}
