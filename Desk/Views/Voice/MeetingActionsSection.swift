import SwiftUI

/// The meeting page's action items: what the model found, to tick, reword, date and file
/// before anything is added, and the to-dos already made from this meeting.
struct MeetingActionsSection: View {
    let meeting: MeetingRecord
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Environment(VoiceController.self) private var voice

    var body: some View {
        let added = store.tasks(fromMeeting: meeting.id, today: appState.today)
        let phase = voice.actionItems[meeting.id]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("ACTION ITEMS").font(Theme.sectionLabel).foregroundStyle(Theme.inkFaint)
                Spacer(minLength: 0)
                switch phase {
                case .finding:
                    ProgressView().controlSize(.small)
                    Text("Looking for action items…").font(Theme.caption).foregroundStyle(Theme.inkMuted)
                case nil, .failed, .found:
                    Button(phase == nil ? "Find Action Items" : "Look Again") { voice.findActionItems(in: meeting) }
                        .buttonStyle(QuietButtonStyle(prominent: phase == nil))
                        .help(voice.copilotModelName.map { "Sends this transcript to \($0), the model chosen on the Chat page" }
                              ?? "Choose a model on the Chat page first")
                        .accessibilityIdentifier("meetings.findActions")
                }
            }
            if case .failed(let message)? = phase {
                Text(message).font(Theme.caption).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if case .found(let items)? = phase {
                if items.isEmpty {
                    Text(added.isEmpty ? "No action items found." : "Nothing more found.").font(Theme.caption).foregroundStyle(Theme.inkMuted)
                } else {
                    suggestions(items)
                }
            }
            ForEach(added) { card in
                HStack(spacing: 9) {
                    StageIcon(stage: card.task.stage, size: 12)
                    Button { appState.showTask(card.id, in: card.source) } label: {
                        Text(card.task.text).font(.system(size: 13.5)).foregroundStyle(Theme.ink).lineLimit(1)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open this to-do")
                    Spacer(minLength: 8)
                    Text(card.listTitle).font(Theme.caption).foregroundStyle(Theme.inkMuted).lineLimit(1)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.hairline))
    }

    @ViewBuilder private func suggestions(_ items: [MeetingAction]) -> some View {
        let lists = store.boardLists(today: appState.today)
        let picked = items.filter { $0.isPicked && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        VStack(spacing: 0) {
            ForEach(items) { item in
                SuggestionRow(item: binding(item), lists: lists, fallback: .day(appState.today))
                    .overlay(alignment: .bottom) { Hairline(color: Theme.ruledLine) }
            }
        }
        HStack(spacing: 8) {
            Text("Nothing is added until you say so.").font(Theme.caption).foregroundStyle(Theme.inkFaint)
            Spacer(minLength: 0)
            Button("Dismiss") { voice.actionItems[meeting.id] = nil }.buttonStyle(QuietButtonStyle())
            Button(picked.isEmpty ? "Add to To-dos" : "Add \(picked.count) to To-dos") { add(picked, keeping: items) }
                .buttonStyle(FilledButtonStyle())
                .disabled(picked.isEmpty)
                .opacity(picked.isEmpty ? 0.4 : 1)
                .accessibilityIdentifier("meetings.addActions")
        }
    }

    private func add(_ picked: [MeetingAction], keeping items: [MeetingAction]) {
        var added: Set<UUID> = []
        for item in picked where store.addTask(item.task(from: meeting), to: item.source ?? .day(appState.today)) { added.insert(item.id) }
        let rest = items.filter { !added.contains($0.id) }
        voice.actionItems[meeting.id] = rest.isEmpty ? nil : .found(rest)
    }

    private func binding(_ item: MeetingAction) -> Binding<MeetingAction> {
        Binding(get: {
            if case .found(let items)? = voice.actionItems[meeting.id], let now = items.first(where: { $0.id == item.id }) { return now }
            return item
        }, set: { new in
            guard case .found(var items)? = voice.actionItems[meeting.id], let i = items.firstIndex(where: { $0.id == item.id }) else { return }
            items[i] = new
            voice.actionItems[meeting.id] = .found(items)
        })
    }
}

private struct SuggestionRow: View {
    @Binding var item: MeetingAction
    let lists: [BoardList]
    let fallback: TaskSource
    @Environment(AppState.self) private var appState
    @State private var pickingDay = false

    var body: some View {
        let source = item.source ?? fallback
        HStack(spacing: 9) {
            Toggle("Add this", isOn: $item.isPicked).toggleStyle(.checkbox).labelsHidden()
                .accessibilityLabel("Add “\(item.text)”")
            TextField("", text: $item.text)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundStyle(item.isPicked ? Theme.ink : Theme.inkMuted)
                .accessibilityLabel("Action item")
            if let owner = item.owner {
                Text(owner).font(Theme.caption).foregroundStyle(Theme.inkMuted).lineLimit(1).fixedSize()
            }
            Button { pickingDay = true } label: {
                pill("calendar", item.due.map { appState.calendar.nearDayString($0, today: appState.today) } ?? "Due", isSet: item.due != nil)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $pickingDay, arrowEdge: .bottom) {
                DayPicker(day: item.due) { item.due = $0; pickingDay = false }
            }
            Menu { ListChoices(lists: lists, current: source) { item.source = $0 } } label: {
                pill("folder", lists.first { $0.source == source }?.title ?? "Today", isSet: true)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
        .padding(.vertical, 6)
    }

    private func pill(_ symbol: String, _ text: String, isSet: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .medium))
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(isSet ? Theme.inkMuted : Theme.inkFaint)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.ink.opacity(0.055)))
        .contentShape(Rectangle())
        .fixedSize()
    }
}
