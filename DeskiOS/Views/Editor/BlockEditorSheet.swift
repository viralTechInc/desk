import SwiftUI

/// New Block / Edit Block. Changes to a block that belongs to a routine ask whether they are
/// for this day only or for the whole routine, as on the Mac.
struct BlockEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let edit: BlockEdit
    @State private var draft: BlockDraft
    @State private var asksSaveScope = false
    @State private var asksDelete = false
    @FocusState private var titleFocused: Bool

    init(edit: BlockEdit) {
        self.edit = edit
        _draft = State(initialValue: edit.draft)
    }

    private var isNew: Bool { edit.occurrence == nil }
    private var isRoutine: Bool { edit.occurrence?.isRecurring ?? false }
    private var isValid: Bool { draft.endMinutes > draft.startMinutes }

    var body: some View {
        NavigationStack {
            DeskForm {
                Section {
                    TextField("Title", text: $draft.title)
                        .focused($titleFocused)
                        .submitLabel(.done)
                }

                Section("Category") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(BlockCategory.allCases) { category in
                            CategoryChip(category: category, isOn: draft.category == category) {
                                draft.category = category
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    DatePicker("Starts", selection: startBinding, displayedComponents: .hourAndMinute)
                    DatePicker("Ends", selection: endBinding, displayedComponents: .hourAndMinute)
                    LabeledContent("Length", value: isValid ? DeskFormat.duration(draft.durationMinutes) : "Ends before it starts")
                }

                Section {
                    HStack(spacing: 0) {
                        ForEach(Weekday.ordered(startingAt: model.calendar.firstWeekday), id: \.self) { weekday in
                            let isOn = draft.weekdays.contains(weekday)
                            Button {
                                draft.weekdays.toggle(weekday)
                            } label: {
                                Text(weekday.letter)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(isOn ? DeskTheme.onAccent : DeskTheme.textSecondary)
                                    .frame(width: 32, height: 32)
                                    .background(isOn ? DeskTheme.accentBlue : DeskTheme.controlFill, in: Circle())
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(weekday.fullName)
                            .accessibilityAddTraits(isOn ? .isSelected : [])
                        }
                    }
                } header: {
                    Text("Repeat")
                } footer: {
                    Text(draft.weekdays.isEmpty ? "Doesn’t repeat." : "A routine: \(draft.weekdays.summary(startingAt: model.calendar.firstWeekday)).")
                }

                Section {
                    TextField("Note", text: $draft.note, axis: .vertical)
                        .lineLimit(2...6)
                }

                if !isNew {
                    Section {
                        // The dialog hangs off the button that asks for it (two dialogs on one
                        // view fight, and iOS 26 anchors the dialog to its source).
                        Button(isRoutine ? "Delete…" : "Delete Block", role: .destructive) { asksDelete = true }
                            .confirmationDialog(isRoutine ? "This block is part of a routine." : "Delete this block?",
                                                isPresented: $asksDelete, titleVisibility: .visible) {
                                if isRoutine {
                                    Button("Skip This Day") { delete(.thisOccurrence) }
                                    Button("Delete the Whole Routine", role: .destructive) { delete(.entireSeries) }
                                } else {
                                    Button("Delete Block", role: .destructive) { delete(.thisOccurrence) }
                                }
                                Button("Cancel", role: .cancel) {}
                            }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isNew ? "New Block" : "Edit Block")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        if isRoutine { asksSaveScope = true } else { save(.thisOccurrence) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValid)
                    .confirmationDialog("This block is part of a routine.", isPresented: $asksSaveScope, titleVisibility: .visible) {
                        Button("Change This Day Only") { save(.thisOccurrence) }
                        Button("Change the Whole Routine") { save(.entireSeries) }
                        Button("Cancel", role: .cancel) {}
                    }
                }
            }
        }
        .tint(DeskTheme.accentBlue)
        .onAppear { titleFocused = isNew }
    }

    // MARK: Times

    private func time(_ minutes: Int) -> Date {
        model.calendar.date(draft.date, minutesFromMidnight: min(minutes, TimeRules.dayMinutes - 1))
    }

    /// Moving the start keeps the block's length.
    private var startBinding: Binding<Date> {
        Binding {
            time(draft.startMinutes)
        } set: { value in
            let length = max(draft.endMinutes - draft.startMinutes, TimeRules.minimumDuration)
            draft.startMinutes = model.calendar.minutesFromMidnight(value)
            draft.endMinutes = min(draft.startMinutes + length, TimeRules.dayMinutes)
        }
    }

    private var endBinding: Binding<Date> {
        Binding {
            time(draft.endMinutes)
        } set: { value in
            draft.endMinutes = model.calendar.minutesFromMidnight(value)
        }
    }

    // MARK: Actions

    private func save(_ scope: EditScope) {
        if let occurrence = edit.occurrence {
            model.store.update(occurrence, with: draft, scope: scope)
        } else {
            model.store.createBlock(draft)
        }
        dismiss()
    }

    private func delete(_ scope: EditScope) {
        if let occurrence = edit.occurrence {
            model.store.delete(occurrence, scope: scope)
        }
        dismiss()
    }
}

private struct CategoryChip: View {
    let category: BlockCategory
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle().fill(category.tone).frame(width: 8, height: 8)
                Text(category.label)
                    .font(.footnote.weight(isOn ? .semibold : .regular))
                    .foregroundStyle(isOn ? DeskTheme.textPrimary : DeskTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .background(isOn ? category.tone.opacity(0.18) : DeskTheme.controlFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isOn ? category.tone : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
