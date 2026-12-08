import SwiftUI

/// EVERY DAY on the Plan page: the things done every day, as chips to tap off. "Edit" opens
/// the list itself. Only on your own desk: a partner's list stays theirs.
struct EveryDaySection: View {
    @Environment(AppModel.self) private var model
    let date: LocalDate

    @State private var editing = false

    var body: some View {
        let lines = model.store.habitLines(on: date)
        let done = lines.filter(\.isDone).count
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("EVERY DAY")
                    .font(DeskFont.sectionLabel)
                    .tracking(1.2)
                    .foregroundStyle(DeskTheme.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                if !lines.isEmpty {
                    Text("\(done) of \(lines.count)")
                        .font(DeskFont.sectionTrailing)
                        .monospacedDigit()
                        .foregroundStyle(done == lines.count ? DeskTheme.accentBlue : DeskTheme.textTertiary)
                        .accessibilityLabel("\(done) of \(lines.count) done")
                }
                Spacer(minLength: 8)
                if !lines.isEmpty {
                    Button("Edit") { editing = true }
                        .font(DeskFont.link)
                        .foregroundStyle(DeskTheme.textSecondary)
                        .accessibilityLabel("Edit the every-day list")
                }
            }

            if lines.isEmpty {
                Button {
                    editing = true
                } label: {
                    HStack(spacing: 12) {
                        Image("icon/addc")
                            .foregroundStyle(DeskTheme.textTertiary)
                        Text("Add what you do every day")
                            .font(DeskFont.task)
                            .foregroundStyle(DeskTheme.textTertiary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
            } else {
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(lines) { line in
                        HabitChip(line: line) {
                            withAnimation(.spring(duration: 0.28, bounce: 0.25)) {
                                model.store.toggleHabit(line.id, on: date)
                            }
                        }
                    }
                }
                .sensoryFeedback(.selection, trigger: done)
            }
        }
        .sheet(isPresented: $editing) {
            HabitListSheet()
                .environment(model)
        }
    }
}

private struct HabitChip: View {
    let line: HabitLine
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                ZStack {
                    if line.isDone {
                        Circle().fill(DeskTheme.accentBlue)
                        Image("icon/check")
                            .resizable()
                            .scaledToFit()
                            .padding(3)
                            .foregroundStyle(DeskTheme.bgApp)
                    } else {
                        Circle().strokeBorder(DeskTheme.textTertiary, lineWidth: 1.5)
                    }
                }
                .frame(width: 18, height: 18)
                Text(line.text)
                    .font(DeskFont.task)
                    .strikethrough(line.isDone, color: DeskTheme.textTertiary)
                    .foregroundStyle(line.isDone ? DeskTheme.textTertiary : DeskTheme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.leading, 9)
            .padding(.trailing, 14)
            .padding(.vertical, 8)
            .background(Capsule(style: .continuous).fill(DeskTheme.bgSurface))
            .overlay(Capsule(style: .continuous).strokeBorder(DeskTheme.borderSubtle, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(line.text)
        .accessibilityValue(line.isDone ? "Done" : "Not done")
        .accessibilityAddTraits(.isToggle)
    }
}

/// The "Every day" list itself: rename in place, drag the handles to reorder, swipe or tap
/// the minus to take something off, add at the bottom.
private struct HabitListSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var addFocused: Bool

    var body: some View {
        let store = model.store
        let habits = store.currentHabits()
        NavigationStack {
            List {
                Section {
                    ForEach(habits) { habit in
                        HabitNameField(habit: habit)
                    }
                    .onMove { store.moveHabits(fromOffsets: $0, toOffset: $1) }
                    .onDelete { offsets in
                        for i in offsets { store.removeHabit(habits[i].id) }
                    }

                    TextField("Add something you do every day", text: $draft)
                        .focused($addFocused)
                        .submitLabel(.next)
                        .onSubmit {
                            store.addHabit(draft)
                            draft = ""
                            addFocused = true   // keep the keyboard up for the next one
                        }
                        .moveDisabled(true)
                        .deleteDisabled(true)
                } footer: {
                    Text("It shows on today and every day after. Taking something off keeps it on the days already gone.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Every day")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if !draft.trimmingCharacters(in: .whitespaces).isEmpty { store.addHabit(draft) }
                        dismiss()
                    }
                }
            }
            .onAppear { if habits.isEmpty { addFocused = true } }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct HabitNameField: View {
    @Environment(AppModel.self) private var model
    let habit: HabitRecord
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .focused($focused)
            .submitLabel(.done)
            .onSubmit(commit)
            .onChange(of: focused) { _, now in if !now { commit() } }
            .onAppear { text = habit.text }
            .onChange(of: habit.text) { _, new in if !focused { text = new } }
    }

    private func commit() {
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            text = habit.text
        } else {
            model.store.renameHabit(habit.id, to: text)
        }
    }
}
