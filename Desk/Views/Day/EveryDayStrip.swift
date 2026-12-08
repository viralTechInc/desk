import SwiftUI

/// EVERY DAY: the things done every day, as a row of chips to tick off under the day's
/// priorities. The list itself is edited in a popover; with nothing on it yet the row is a
/// single quiet invitation.
struct EveryDayStrip: View {
    @Environment(PlannerStore.self) private var store
    let date: LocalDate

    @State private var editing = false

    var body: some View {
        let lines = store.habitLines(on: date)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SectionLabel(text: "Every day")
                    .fixedSize()
                if !lines.isEmpty {
                    let done = lines.filter(\.isDone).count
                    Text("\(done) of \(lines.count)")
                        .font(Theme.caption)
                        .monospacedDigit()
                        .foregroundStyle(done == lines.count ? Theme.accent : Theme.inkFaint)
                        .accessibilityLabel("\(done) of \(lines.count) done")
                }
                Spacer(minLength: 0)
                Button(lines.isEmpty ? "Add what you do every day…" : "Edit") { editing = true }
                    .buttonStyle(.plain)
                    .font(Theme.caption)
                    .foregroundStyle(lines.isEmpty ? Theme.inkMuted : Theme.inkFaint)
                    .help("The things you do every day. They show on today and every day after.")
                    .accessibilityIdentifier("everyDay.edit")
                    .popover(isPresented: $editing, arrowEdge: .bottom) {
                        HabitListEditor()
                            .environment(store)
                    }
            }

            if !lines.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        HabitChip(line: line, identifier: "everyDay.\(index + 1)") {
                            withAnimation(.spring(duration: 0.28, bounce: 0.25)) {
                                store.toggleHabit(line.id, on: date)
                            }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct HabitChip: View {
    let line: HabitLine
    let identifier: String
    let toggle: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 7) {
                CheckCircle(done: line.isDone, emphasized: hovering)
                    .scaleEffect(0.85)
                Text(line.text)
                    .font(.system(size: 13.5))
                    .strikethrough(line.isDone, color: Theme.inkFaint)
                    .foregroundStyle(line.isDone ? Theme.inkFaint : Theme.ink)
                    .lineLimit(1)
            }
            .padding(.leading, 6)
            .padding(.trailing, 11)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(hovering ? Theme.surfaceRaised : Theme.surface)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(hovering ? Theme.hairlineStrong : Theme.hairline, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(line.isDone ? "Mark as not done" : "Mark as done")
        .accessibilityLabel(line.text)
        .accessibilityValue(line.isDone ? "Done" : "Not done")
        .accessibilityIdentifier(identifier)
    }
}

/// The "Every day" list itself: rename in place, drag to reorder, remove, add at the bottom.
struct HabitListEditor: View {
    @Environment(PlannerStore.self) private var store
    @State private var draft = ""
    @FocusState private var focus: UUID?
    @FocusState private var addFocused: Bool

    var body: some View {
        let habits = store.currentHabits()
        VStack(alignment: .leading, spacing: 10) {
            Text("Every day")
                .font(.system(size: 17, design: .serif))
                .foregroundStyle(Theme.ink)
            Text("What you do every day. It shows on today and every day after; days already gone keep their own list.")
                .font(Theme.caption)
                .foregroundStyle(Theme.inkMuted)
                .fixedSize(horizontal: false, vertical: true)

            if !habits.isEmpty {
                List {
                    ForEach(habits) { habit in
                        HabitEditRow(habit: habit, focus: $focus)
                    }
                    .onMove { store.moveHabits(fromOffsets: $0, toOffset: $1) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .frame(height: min(CGFloat(habits.count) * HabitEditRow.height + 4, 300))
            }

            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.inkFaint)
                    .frame(width: 18)
                TextField("", text: $draft, prompt: Text("Add something you do every day").foregroundStyle(Theme.inkFaint))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($addFocused)
                    .onSubmit {
                        store.addHabit(draft)
                        draft = ""
                        addFocused = true   // ready for the next one
                    }
                    .accessibilityIdentifier("everyDay.add")
            }
            .padding(.vertical, 4)
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { if habits.isEmpty { addFocused = true } }
    }
}

private struct HabitEditRow: View {
    @Environment(PlannerStore.self) private var store
    let habit: HabitRecord
    var focus: FocusState<UUID?>.Binding

    @State private var text = ""

    /// One row, insets included (the list's height is worked out from it).
    static let height: CGFloat = 28

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10))
                .foregroundStyle(Theme.inkFaint)
                .frame(width: 18)
                .help("Drag to reorder")
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused(focus, equals: habit.id)
                .onSubmit(commit)
                .onChange(of: focus.wrappedValue) { old, _ in
                    if old == habit.id { commit() }
                }
            Button {
                store.removeHabit(habit.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.inkFaint)
            .help("Take off the list from today on")
            .accessibilityLabel("Remove \(habit.text)")
        }
        .frame(height: Self.height - 6)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
        .onAppear { text = habit.text }
        .onChange(of: habit.text) { _, new in if focus.wrappedValue != habit.id { text = new } }
    }

    private func commit() {
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            text = habit.text
        } else {
            store.renameHabit(habit.id, to: text)
        }
    }
}
