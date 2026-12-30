import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

/// To-dos: every project's tasks, today's and this week's on one Kanban board. Cards are the
/// same tasks the other pages show; ticking, changing or moving one here changes it there.
/// Clicking a card opens its details beside the board. Like Projects, the board is always
/// mine: a partner's desk never shows on it.
struct BoardView: View {
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store

    @AppStorage("board.scope") private var savedScope: BoardScope = .everything
    @AppStorage("board.dates") private var dates: BoardDates = .all
    @AppStorage("board.sort") private var sort: BoardSort = .list
    /// Raw values of the hidden columns, comma separated.
    @AppStorage("board.hidden") private var hiddenColumns = ""
    @State private var search = ""
    @State private var showsAllDone = false
    /// Where new to-dos go, once chosen (else the first list the filter shows).
    @State private var chosenTarget: TaskSource?

    /// Finished cards stay on the board this long unless "older" is opened.
    static let doneDays = 7
    private static let columnGap: CGFloat = 12
    private static let columnWidths: ClosedRange<CGFloat> = 180...340
    static let panelWidth: CGFloat = 340

    var body: some View {
        let lists = store.boardLists(today: appState.today)
        // A remembered folder or project may have been deleted since.
        let scope = isValid(savedScope, in: lists) ? savedScope : .everything
        let board = TaskBoard(lists: lists, scope: scope, dates: dates, sort: sort, search: search,
                              doneSince: showsAllDone ? nil : doneSince, today: appState.today, calendar: appState.calendar)
        let targets = lists.filter(scope.includes)
        let target = targets.first { $0.source == chosenTarget } ?? targets.first
        let hidden = hiddenStages
        let stages = TaskStage.allCases.filter { !hidden.contains($0) }
        let isFiltered = scope != .everything || dates != .all || !search.isEmpty

        VStack(alignment: .leading, spacing: 0) {
            header(open: board.openCount, scope: scope, lists: lists, isFiltered: isFiltered)

            HStack(spacing: 0) {
                GeometryReader { geo in
                    let count = CGFloat(max(stages.count, 1))
                    let room = geo.size.width - Theme.margin * 2 - Self.columnGap * (count - 1)
                    let width = min(max(room / count, Self.columnWidths.lowerBound), Self.columnWidths.upperBound)
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: Self.columnGap) {
                                ForEach(stages) { stage in
                                    BoardColumn(stage: stage, cards: board.cards(in: stage), lists: lists,
                                                targets: targets, target: target, dates: dates, isFiltered: isFiltered,
                                                olderDone: stage == .done ? board.olderDoneCount : 0,
                                                showsAllDone: $showsAllDone,
                                                onTarget: { chosenTarget = $0 })
                                        .frame(width: width)
                                        .id(stage)
                                }
                            }
                            .padding(.horizontal, Theme.margin)
                            .frame(height: geo.size.height)
                        }
                        .scrollDisabled(width > Self.columnWidths.lowerBound)
                        .scrollIndicators(.automatic)
                        // The panel narrows the board: keep the opened card in sight.
                        .onChange(of: appState.openTaskID) { _, id in
                            guard let id, let stage = stages.first(where: { board.cards(in: $0).contains { $0.id == id } }) else { return }
                            Task { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(stage) } }
                        }
                    }
                }

                if let id = appState.openTaskID, let list = lists.first(where: { $0.tasks.contains { $0.id == id } }) {
                    TaskDetail(id: id, source: list.source, lists: lists) { appState.openTaskID = nil }
                        .id(id)
                        .frame(width: Self.panelWidth)
                        .background(Theme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairlineStrong, lineWidth: 1))
                        .padding(.leading, 14)
                        .padding(.trailing, Theme.margin)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .padding(.bottom, Theme.pageBottom)
            .animation(.easeOut(duration: 0.18), value: appState.openTaskID == nil)
        }
        .id(store.pageGeneration)
    }

    // MARK: Header

    @ViewBuilder
    private func header(open: Int, scope: BoardScope, lists: [BoardList], isFiltered: Bool) -> some View {
        let heading = BoardHeading(open: open)
        let filters = HStack(spacing: 6) {
            if isFiltered {
                Button("Clear") {
                    savedScope = .everything
                    dates = .all
                    search = ""
                }
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("board.clear")
            }
            BoardSearchField(text: $search)
                .frame(minWidth: 120, idealWidth: 170, maxWidth: 170)
            BoardFilterMenu(scope: scope, lists: lists, folders: store.folderRecords()) { savedScope = $0 }
            choiceMenu("Dates", $dates, symbol: "calendar", isActive: dates != .all, id: "board.dates")
            choiceMenu("Sort", $sort, symbol: "arrow.up.arrow.down", isActive: sort != .list, id: "board.sort")
            columnsMenu
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                heading
                Spacer(minLength: 16)
                filters
            }
            VStack(alignment: .leading, spacing: 10) {
                heading
                filters
            }
        }
        .padding(.horizontal, Theme.margin)
        .padding(.top, Theme.headerTop)
        .padding(.bottom, 16)
    }

    private func choiceMenu<T: CaseIterable & Identifiable & Hashable>(_ name: String, _ value: Binding<T>, symbol: String,
                                                                       isActive: Bool, id: String) -> some View where T: BoardChoice, T.AllCases: RandomAccessCollection {
        FilterMenu(title: value.wrappedValue.label, name: name, symbol: symbol, isActive: isActive, id: id) {
            Picker(name, selection: value) {
                ForEach(T.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }

    private var hiddenStages: Set<TaskStage> {
        let hidden = Set(hiddenColumns.split(separator: ",").compactMap { TaskStage(rawValue: String($0)) })
        return hidden.count == TaskStage.allCases.count ? [] : hidden
    }

    private var columnsMenu: some View {
        let hidden = hiddenStages
        let shown = TaskStage.allCases.count - hidden.count
        return FilterMenu(title: hidden.isEmpty ? "All columns" : "\(shown) column\(shown == 1 ? "" : "s")", name: "Columns",
                          symbol: "rectangle.split.3x1", isActive: !hidden.isEmpty, id: "board.columns") {
            ForEach(TaskStage.allCases) { stage in
                Toggle(stage.label, isOn: Binding(get: { !hidden.contains(stage) }, set: { show in
                    var next = hidden
                    if show { next.remove(stage) } else { next.insert(stage) }
                    guard next.count < TaskStage.allCases.count else { return }
                    hiddenColumns = TaskStage.allCases.filter(next.contains).map(\.rawValue).joined(separator: ",")
                }))
            }
            Divider()
            Button("Show All") { hiddenColumns = "" }.disabled(hidden.isEmpty)
        }
    }

    private var doneSince: Date {
        let first = appState.calendar.adding(days: 1 - Self.doneDays, to: appState.today)
        return appState.calendar.startOfDay(first)
    }

    private func isValid(_ scope: BoardScope, in lists: [BoardList]) -> Bool {
        switch scope {
        case .everything, .noProject: true
        case .folder(let id): store.folderRecord(id) != nil
        case .project: lists.contains(where: scope.includes)
        }
    }
}

private protocol BoardChoice { var label: String { get } }
extension BoardDates: BoardChoice {}
extension BoardSort: BoardChoice {}

private struct BoardHeading: View {
    let open: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("To-dos")
                .font(Theme.weekHeading)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("boardHeading")
            Text(open == 0 ? "Nothing open" : "\(open) open")
                .font(Theme.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.inkMuted)
                .accessibilityIdentifier("board.openCount")
        }
        .fixedSize()
    }
}

// MARK: - Filters

/// A quiet pull-down in the board's header; tinted while it narrows or reorders the board.
private struct FilterMenu<Content: View>: View {
    let title: String
    let name: String
    let symbol: String
    let isActive: Bool
    let id: String
    @ViewBuilder let content: Content

    var body: some View {
        Menu { content } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .medium))
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold)).opacity(0.7)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isActive ? Theme.accent : Theme.inkMuted)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isActive ? Theme.selection : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(name)
        .accessibilityLabel("\(name): \(title)")
        .accessibilityIdentifier(id)
    }
}

/// Everything, tasks in no project, a whole folder, or one project.
private struct BoardFilterMenu: View {
    let scope: BoardScope
    let lists: [BoardList]
    let folders: [FolderRecord]
    let onSelect: (BoardScope) -> Void

    var body: some View {
        FilterMenu(title: title, name: "Projects", symbol: "folder", isActive: scope != .everything, id: "board.filter") {
            option("All projects", .everything)
            option("Not in a project", .noProject)
            Divider()
            ForEach(lists.filter { $0.folderID == nil }) { list in
                if case .project(let id) = list.source { option(list.title, .project(id)) }
            }
            ForEach(folders) { folder in
                Menu(folder.name) {
                    option("All of \(folder.name)", .folder(folder.id))
                    Divider()
                    ForEach(lists.filter { $0.folderID == folder.id }) { list in
                        if case .project(let id) = list.source { option(list.title, .project(id)) }
                    }
                }
            }
        }
    }

    private func option(_ label: String, _ value: BoardScope) -> some View {
        Toggle(label, isOn: Binding(get: { scope == value }, set: { _ in onSelect(value) }))
    }

    private var title: String {
        switch scope {
        case .everything: "All projects"
        case .noProject: "Not in a project"
        case .folder(let id): folders.first { $0.id == id }?.name ?? "Folder"
        case .project(let id): lists.first { $0.source == .project(id) }?.title ?? "Project"
        }
    }
}

private struct BoardSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(Theme.inkFaint)
                .accessibilityHidden(true)
            TextField("", text: $text, prompt: Text("Search").foregroundStyle(Theme.inkFaint))
                .textFieldStyle(.plain)
                .font(Theme.caption)
                .foregroundStyle(Theme.ink)
                .onExitCommand { text = "" }
                .accessibilityLabel("Search to-dos")
                .accessibilityIdentifier("board.search")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.inkFaint)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// A menu of lists, folders as submenus: where a new to-do goes, or where to move one.
struct ListChoices: View {
    let lists: [BoardList]
    let current: TaskSource?
    let onSelect: (TaskSource) -> Void

    var body: some View {
        ForEach(lists.filter { $0.folderID == nil }) { choice($0) }
        ForEach(folders, id: \.id) { folder in
            Menu(folder.name) {
                ForEach(lists.filter { $0.folderID == folder.id }) { choice($0) }
            }
        }
    }

    private func choice(_ list: BoardList) -> some View {
        Toggle(list.title, isOn: Binding(get: { list.source == current }, set: { _ in onSelect(list.source) }))
    }

    private var folders: [(id: UUID, name: String)] {
        var seen: Set<UUID> = []
        return lists.compactMap { list in
            guard let id = list.folderID, seen.insert(id).inserted else { return nil }
            return (id, list.folderName ?? "Folder")
        }
    }
}

// MARK: - Columns

/// What a dragged card carries. JSON rather than text, so dropping one on a note types nothing.
private struct CardDrag: Codable, Transferable {
    var boardCardID: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// A column's ring: empty, half or full like the work itself, in the column's colour.
struct StageIcon: View {
    let stage: TaskStage
    var size: CGFloat = 13

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(Theme.color(stage))
            .frame(width: size + 3)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch stage {
        case .backlog: "circle.dotted"
        case .todo: "circle"
        case .doing: "circle.lefthalf.filled"
        case .followup: "arrow.clockwise.circle"
        case .waiting: "pause.circle"
        case .done: "checkmark.circle.fill"
        }
    }
}

private struct BoardColumn: View {
    let stage: TaskStage
    let cards: [BoardCard]
    let lists: [BoardList]
    let targets: [BoardList]
    let target: BoardList?
    let dates: BoardDates
    let isFiltered: Bool
    let olderDone: Int
    @Binding var showsAllDone: Bool
    let onTarget: (TaskSource) -> Void

    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @State private var isTargeted = false
    @State private var isAdding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                StageIcon(stage: stage)
                Text(stage.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text("\(cards.count)")
                    .font(Theme.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkMuted)
                    .accessibilityIdentifier("board.\(stage.rawValue).count")
                Spacer(minLength: 0)
                if stage != .done, target != nil {
                    Button { isAdding.toggle() } label: {
                        Image(systemName: isAdding ? "xmark" : "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.inkMuted)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isAdding ? "Stop adding" : "Add to \(stage.label)")
                    .accessibilityLabel(isAdding ? "Stop adding" : "Add to \(stage.label)")
                    .accessibilityIdentifier("board.\(stage.rawValue).new")
                }
            }
            .padding(.leading, 4)
            .frame(height: 22)

            ScrollView(.vertical) {
                LazyVStack(spacing: 8) {
                    if isAdding, let target {
                        NewCard(stage: stage, target: target, targets: targets, onTarget: onTarget,
                                onCancel: { isAdding = false }) { add($0, to: target.source) }
                    }
                    ForEach(cards) { card in
                        CardView(card: card, lists: lists) { setStage($0, card.id) }
                            .draggable(CardDrag(boardCardID: card.id))
                    }
                    if cards.isEmpty, !isAdding {
                        Text(emptyText)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.inkFaint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                    if stage == .done, olderDone > 0 || showsAllDone {
                        Button(showsAllDone ? "Show the last \(BoardView.doneDays) days only" : "Show \(olderDone) older") {
                            showsAllDone.toggle()
                        }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("board.olderDone")
                    }
                }
                .padding(1)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isTargeted ? Theme.color(stage).opacity(0.10) : .clear)
            .padding(-5))
        .contentShape(Rectangle())
        .dropDestination(for: CardDrag.self) { drags, _ in
            drags.forEach { setStage(stage, $0.boardCardID) }
            return !drags.isEmpty
        } isTargeted: { isTargeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stage.label)
        .accessibilityIdentifier("board.\(stage.rawValue)")
    }

    /// A to-do added while the board shows only today or this week is planned for then, so it
    /// doesn't vanish on Return.
    private func add(_ text: String, to source: TaskSource) {
        var tasks = [TaskItem(text: text)]
        tasks.setStage(stage, id: tasks[0].id)
        if case .project = source {
            if dates == .today { tasks[0].plan = .day(appState.today) }
            if dates == .thisWeek { tasks[0].plan = .week(appState.today) }
        }
        store.addTask(tasks[0], to: source)
    }

    /// Looks the task up among all lists: a dropped card comes from another column.
    private func setStage(_ stage: TaskStage, _ id: UUID) {
        guard let list = lists.first(where: { $0.tasks.contains { $0.id == id } }) else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            store.editTasks(in: list.source) { $0.setStage(stage, id: id, on: appState.today) }
        }
    }

    private var emptyText: String {
        if isFiltered { return "Nothing with this filter" }
        return switch stage {
        case .backlog: "Someday, not yet"
        case .todo: "All clear"
        case .doing: "Drag a card here when you start"
        case .followup: "People to get back to"
        case .waiting: "Things others owe you"
        case .done: olderDone > 0 ? "Nothing in the last \(BoardView.doneDays) days" : "Finished to-dos land here"
        }
    }
}

/// Type and press Return; stays for the next one. The line under it says which list it goes to.
private struct NewCard: View {
    let stage: TaskStage
    let target: BoardList
    let targets: [BoardList]
    let onTarget: (TaskSource) -> Void
    let onCancel: () -> Void
    let onAdd: (String) -> Void

    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("", text: $draft, prompt: Text("What needs doing?").foregroundStyle(Theme.inkFaint))
                .textFieldStyle(.plain)
                .font(Theme.eventLabel)
                .foregroundStyle(Theme.ink)
                .focused($focused)
                .onSubmit(submit)
                .onExitCommand(perform: onCancel)
                // After the button's own event, or a focused search field keeps the keyboard.
                .task {
                    try? await Task.sleep(for: .milliseconds(30))
                    focused = true
                }
                .accessibilityLabel("Add to \(stage.label)")
                .accessibilityIdentifier("board.\(stage.rawValue).add")
            Menu {
                ListChoices(lists: targets, current: target.source, onSelect: onTarget)
            } label: {
                HStack(spacing: 4) {
                    Text("in \(target.title)").lineLimit(1)
                    if targets.count > 1 { Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold)) }
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.inkMuted)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .disabled(targets.count < 2)
            .accessibilityLabel("Goes in \(target.title)")
            .accessibilityIdentifier("board.\(stage.rawValue).target")
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.color(stage).opacity(0.7), lineWidth: 1))
    }

    private func submit() {
        let text = draft.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.15)) { onAdd(text) }
        draft = ""
        focused = true
    }
}

// MARK: - Cards

private struct CardView: View {
    let card: BoardCard
    let lists: [BoardList]
    let onStage: (TaskStage) -> Void

    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    private var task: TaskItem { card.task }
    private var isOpen: Bool { appState.openTaskID == card.id }

    var body: some View {
        let tint = Theme.color(task.stage)
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(card.listTitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.inkMuted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button { onStage(task.isDone ? .todo : .done) } label: {
                    CheckCircle(done: task.isDone, emphasized: hovering)
                        .scaleEffect(0.84)
                }
                .buttonStyle(.plain)
                .opacity(hovering || task.isDone ? 1 : 0.55)
                .help(task.isDone ? "Mark as not done" : "Mark as done")
                .accessibilityLabel(task.isDone ? "Done" : "Not done")
                .accessibilityIdentifier("board.check.\(task.text)")
            }
            Text(task.text)
                .font(Theme.eventLabel)
                .foregroundStyle(task.isDone ? Theme.inkMuted : Theme.ink)
                .strikethrough(task.isDone, color: Theme.inkFaint)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("board.card.\(task.text)")
            TaskChips(task: task, source: card.source)
                .padding(.top, 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(shape.fill(tint.opacity(colorScheme == .dark ? (hovering ? 0.15 : 0.10) : (hovering ? 0.12 : 0.07))))
        .background(shape.fill(Theme.surface))
        .overlay(shape.strokeBorder(isOpen ? tint : tint.opacity(hovering ? 0.5 : 0.28), lineWidth: isOpen ? 1.5 : 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { appState.openTaskID = isOpen ? nil : card.id }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Open") { appState.openTaskID = card.id }
        .contextMenu { menu }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    @ViewBuilder private var menu: some View {
        Button("Open") { appState.openTaskID = card.id }
        Divider()
        Menu("Column") {
            ForEach(TaskStage.allCases) { stage in
                Toggle(stage.label, isOn: Binding(get: { task.stage == stage }, set: { _ in onStage(stage) }))
            }
        }
        Menu("Flag") { FlagChoices(current: task.priority) { flag in store.updateTask(task.id, in: card.source) { $0.priority = flag } } }
        Menu("Plan for") { PlanChoices(source: card.source, plan: task.plan) { store.planTask(task.id, in: card.source, for: $0) } }
        Menu("Move to List") {
            ListChoices(lists: lists, current: card.source) { store.moveTask(task.id, from: card.source, to: $0) }
        }
        Divider()
        Button("Delete", role: .destructive) {
            withAnimation(.easeOut(duration: 0.15)) {
                store.editTasks(in: card.source) { $0.remove(id: task.id) }
            }
        }
    }
}
