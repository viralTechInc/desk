import SwiftUI

/// The notebook half of a day: top priorities, what's up next, and the brain dump
/// (a task list over free writing). A partner's page shows the same things, read-only.
struct PlanPage: View {
    @Environment(AppModel.self) private var model
    @Bindable var page: DayPageEditor
    let date: LocalDate

    @State private var newTask = ""
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case priority(Int)
        case newTask
        case task(UUID)
        case freeWrite
    }

    private var isReadOnly: Bool { model.isReadOnly }

    var body: some View {
        VStack(alignment: .leading, spacing: DeskTheme.sectionGap) {
            priorities
            if !isReadOnly { EveryDaySection(date: date) }
            UpNextCard(date: date)
            brainDump
        }
        .onChange(of: focus) { old, _ in
            // Leaving an extra priority line empty takes it away again (never below three).
            if case .priority(let index)? = old { page.removePriorityIfEmpty(at: index) }
            if case .task? = old { page.tasks.pruneBlank() }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focus = nil }
            }
        }
    }

    // MARK: Top priorities

    private var priorities: some View {
        let filled = page.priorities.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        return VStack(alignment: .leading, spacing: 2) {
            SectionHeader(title: "Top priorities", trailing: "\(filled) of \(page.priorities.count)")
            ForEach(Array(page.priorities.enumerated()), id: \.offset) { index, text in
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 14) {
                        Text("\(index + 1).")
                            .font(DeskFont.serifBody)
                            .foregroundStyle(DeskTheme.textTertiary)
                            .fixedSize()
                            .frame(width: 14, alignment: .leading)
                        if isReadOnly {
                            Text(text.isEmpty ? "What matters most?" : text)
                                .foregroundStyle(text.isEmpty ? DeskTheme.textTertiary : DeskTheme.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            TextField("", text: priorityBinding(index),
                                      prompt: Text("What matters most?").foregroundStyle(DeskTheme.textTertiary),
                                      axis: .vertical)
                                .foregroundStyle(DeskTheme.textPrimary)
                                .focused($focus, equals: .priority(index))
                                .submitLabel(.next)
                        }
                    }
                    .font(DeskFont.priority)
                    .padding(.vertical, 12)
                    Rule()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Priority \(index + 1)")
            }
        }
    }

    /// Return moves to the next line, adding one after the last.
    private func priorityBinding(_ index: Int) -> Binding<String> {
        Binding {
            page.priorities.indices.contains(index) ? page.priorities[index] : ""
        } set: { value in
            guard value.contains("\n") else { return page.setPriority(value, at: index) }
            page.setPriority(value.replacingOccurrences(of: "\n", with: ""), at: index)
            if index == page.priorities.count - 1 {
                focus = .priority(page.insertPriority(after: index))
            } else {
                focus = .priority(index + 1)
            }
        }
    }

    // MARK: Brain dump

    private var brainDump: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Brain dump")

            if !isReadOnly {
                HStack(spacing: 12) {
                    Image("icon/addc")
                        .foregroundStyle(DeskTheme.textTertiary)
                    TextField("", text: $newTask, prompt: Text("Add a task…").foregroundStyle(DeskTheme.textTertiary))
                        .font(DeskFont.task)
                        .foregroundStyle(DeskTheme.textPrimary)
                        .focused($focus, equals: .newTask)
                        .submitLabel(.done)
                        .onSubmit(addTask)
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
                .onTapGesture { focus = .newTask }
            } else {
                Color.clear.frame(height: 12)
            }

            if !isReadOnly {
                ForEach(model.store.plannedTasks(on: date, today: model.today)
                        + model.store.plannedTasks(inWeekOf: date, today: model.today)) { plannedRow($0) }
            }
            ForEach(page.tasks) { task in
                taskRow(task)
            }

            freeWrite
                .padding(.top, 14)
        }
    }

    /// A project's task planned for this day or its week. It stays in its project; ticking it
    /// here finishes it there.
    private func plannedRow(_ card: BoardCard) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Button {
                    model.store.editTasks(in: card.source) { $0.toggle(id: card.id, on: date) }
                } label: {
                    Checkbox(isOn: card.task.isDone)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(card.task.isDone ? "Done" : "Not done")
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.task.text)
                        .font(DeskFont.task)
                        .strikethrough(card.task.isDone)
                        .foregroundStyle(card.task.isDone ? DeskTheme.textTertiary : DeskTheme.textPrimary)
                    Text(card.listTitle)
                        .font(.caption)
                        .foregroundStyle(DeskTheme.textTertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3.5)
            }
            Rule()
        }
    }

    private func addTask() {
        let text = newTask.trimmingCharacters(in: .whitespaces)
        newTask = ""
        guard !text.isEmpty else { return }
        // Straight under the field it was typed in, where it can be seen above the keyboard.
        page.tasks.insert(TaskItem(text: text), at: 0)
        focus = .newTask   // keep the keyboard up for the next one
    }

    private func taskRow(_ task: TaskItem) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Button {
                    page.tasks.toggle(id: task.id, on: date)
                } label: {
                    Checkbox(isOn: task.isDone)
                }
                .buttonStyle(PressableStyle())
                .disabled(isReadOnly)
                .accessibilityLabel(task.isDone ? "Done" : "Not done")

                Group {
                    if isReadOnly {
                        Text(task.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        TextField("", text: taskBinding(task.id), axis: .vertical)
                            .focused($focus, equals: .task(task.id))
                    }
                }
                .font(DeskFont.task)
                .strikethrough(task.isDone)
                .foregroundStyle(task.isDone ? DeskTheme.textTertiary : DeskTheme.textPrimary)
                .padding(.vertical, 3.5)
            }
            Rule()
        }
        .contextMenu {
            if !isReadOnly {
                Button("Delete Task", systemImage: "trash", role: .destructive) {
                    page.tasks.remove(id: task.id)
                }
            }
        }
    }

    /// Return ends editing instead of adding a line break to a task.
    private func taskBinding(_ id: UUID) -> Binding<String> {
        Binding {
            page.tasks.first { $0.id == id }?.text ?? ""
        } set: { value in
            page.tasks.setText(value.replacingOccurrences(of: "\n", with: ""), id: id)
            if value.contains("\n") { focus = nil }
        }
    }

    @ViewBuilder
    private var freeWrite: some View {
        if isReadOnly {
            if !page.brainDump.isEmpty {
                Text(page.brainDump)
                    .font(DeskFont.note)
                    .lineSpacing(4)
                    .foregroundStyle(DeskTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            TextField("", text: $page.brainDump, prompt: Text("Free write…").foregroundStyle(DeskTheme.textTertiary),
                      axis: .vertical)
                .font(DeskFont.note)
                .lineSpacing(4)
                .lineLimit(2...)
                .foregroundStyle(DeskTheme.textSecondary)
                .focused($focus, equals: .freeWrite)
                .accessibilityLabel("Free write")
        }
    }
}

/// The round task checkbox: an outline when open, filled blue with the design's check when done.
/// Shared by the day's brain dump and a project's task list.
struct Checkbox: View {
    let isOn: Bool

    var body: some View {
        ZStack {
            if isOn {
                Circle().fill(DeskTheme.accentBlue)
                Image("icon/check").foregroundStyle(DeskTheme.bgApp)
            } else {
                Circle().strokeBorder(DeskTheme.textTertiary, lineWidth: 1.5)
            }
        }
        .frame(width: 20, height: 20)
        .padding(.vertical, 4)
        .padding(.trailing, 6)
        .contentShape(Rectangle())
        .padding(.trailing, -6)
    }
}

/// "Up next · in 25 min", the block itself, then what follows it. While a block is under way
/// the card shows that one instead, with the time it has left.
private struct UpNextCard: View {
    @Environment(AppModel.self) private var model
    let date: LocalDate

    var body: some View {
        let status = model.upNext(on: date)
        let isToday = date == model.today
        let shown = status.current ?? status.upcoming.first
        let following = status.current == nil ? status.upcoming.dropFirst().first : status.upcoming.first

        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: status.current != nil ? "Now" : "Up next",
                          trailing: trailing(status, isToday: isToday), trailingColor: model.ownerAccent)

            if let shown {
                Button {
                    switch shown {
                    case .block(let occurrence): model.edit(occurrence)
                    case .external(let event): model.shownEvent = event
                    }
                } label: {
                    Group {
                        switch shown {
                        case .block(let occurrence):
                            TimeBlockCard(title: occurrence.displayTitle,
                                          detail: "\(DeskFormat.range(occurrence.startMinutes, occurrence.endMinutes)) · \(DeskFormat.duration(occurrence.durationMinutes))",
                                          tone: occurrence.category.tone)
                        case .external(let event):
                            TimeBlockCard(title: event.displayTitle, detail: DeskFormat.eventDetail(event), tone: event.color,
                                          symbol: event.conference == nil ? "calendar" : "video.fill", isOutlined: true)
                        }
                    }
                    .frame(height: 58)
                }
                .buttonStyle(PressableStyle())
                .disabled(model.isReadOnly && !shown.isExternal)
            } else {
                Text(isToday && !model.entries(on: date).isEmpty ? "Nothing else on the schedule today." : "Nothing on the schedule yet.")
                    .font(DeskFont.subtitle)
                    .foregroundStyle(DeskTheme.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            }

            if let following {
                Text("Then  \(following.title) · \(TimeFormat.clock(following.startMinutes))")
                    .font(.footnote)
                    .foregroundStyle(DeskTheme.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.top, 14)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .surfaceCard()
    }

    private func trailing(_ status: ScheduleMerger.Status, isToday: Bool) -> String? {
        guard isToday else { return nil }
        if let left = status.remainingMinutes { return "\(DeskFormat.duration(left)) left" }
        if let wait = status.minutesUntilNext { return DeskFormat.until(wait) }
        return nil
    }
}
