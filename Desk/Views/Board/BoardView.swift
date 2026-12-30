import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

/// To-dos: every project's tasks, today's and this week's on one Kanban board. Cards are the
/// same tasks the other pages show; ticking, renaming or moving one here changes it there.
/// Like Projects, the board is always mine: a partner's desk never shows on it.
struct BoardView: View {
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store

    @AppStorage("board.scope") private var savedScope: BoardScope = .everything
    @State private var search = ""
    @State private var showsAllDone = false
    /// Where new to-dos go, once chosen (else the first list the filter shows).
    @State private var chosenTarget: TaskSource?

    /// Finished cards stay on the board this long unless "older" is opened.
    static let doneDays = 7

    var body: some View {
        let lists = store.boardLists(today: appState.today)
        // A remembered folder or project may have been deleted since.
        let scope = isValid(savedScope, in: lists) ? savedScope : .everything
        let board = TaskBoard(lists: lists, scope: scope, search: search, doneSince: showsAllDone ? nil : doneSince)
        let targets = lists.filter(scope.includes)
        let target = targets.first { $0.source == chosenTarget } ?? targets.first

        VStack(alignment: .leading, spacing: 0) {
            PageHeader(showsNavigation: false) {
                BoardHeading(open: board.todo.count + board.doing.count)
            }

            HStack(spacing: 10) {
                BoardFilterMenu(scope: scope, lists: lists, folders: store.folderRecords()) { savedScope = $0 }
                BoardSearchField(text: $search)
                    .frame(maxWidth: 260)
                if scope != .everything || !search.isEmpty {
                    Button("Clear") {
                        savedScope = .everything
                        search = ""
                    }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityIdentifier("board.clear")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, 14)

            HStack(alignment: .top, spacing: 14) {
                ForEach(TaskStage.allCases) { stage in
                    BoardColumn(stage: stage, cards: board.cards(in: stage), lists: lists,
                                targets: targets, target: target,
                                isFiltered: scope != .everything || !search.isEmpty,
                                olderDone: stage == .done ? board.olderDoneCount : 0,
                                showsAllDone: $showsAllDone,
                                onTarget: { chosenTarget = $0 })
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, Theme.pageBottom)
        }
        .id(store.pageGeneration)
    }

    private var doneSince: Date {
        let first = appState.calendar.adding(days: 1 - Self.doneDays, to: appState.today)
        return appState.calendar.startOfDay(first)
    }

    private func isValid(_ scope: BoardScope, in lists: [BoardList]) -> Bool {
        switch scope {
        case .everything, .today, .thisWeek: true
        case .folder(let id): store.folderRecord(id) != nil
        case .project: lists.contains(where: scope.includes)
        }
    }
}

private struct BoardHeading: View {
    let open: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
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
    }
}

// MARK: - Filters

/// Everything, today, this week, a whole folder, or one project.
private struct BoardFilterMenu: View {
    let scope: BoardScope
    let lists: [BoardList]
    let folders: [FolderRecord]
    let onSelect: (BoardScope) -> Void

    var body: some View {
        Menu {
            option("Everything", .everything)
            option("Today", .today)
            option("This week", .thisWeek)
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
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 11, weight: .semibold))
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .font(Theme.toolbar)
            .foregroundStyle(scope == .everything ? Theme.inkMuted : Theme.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(scope == .everything ? .clear : Theme.selection))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.hairlineStrong, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose which to-dos to show")
        .accessibilityLabel("Show: \(title)")
        .accessibilityIdentifier("board.filter")
    }

    private func option(_ label: String, _ value: BoardScope) -> some View {
        Toggle(label, isOn: Binding(get: { scope == value }, set: { _ in onSelect(value) }))
    }

    private var title: String {
        switch scope {
        case .everything: "Everything"
        case .today: "Today"
        case .thisWeek: "This week"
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
            TextField("", text: $text, prompt: Text("Search to-dos").foregroundStyle(Theme.inkFaint))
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
        .padding(.vertical, 7)
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.hairlineStrong, lineWidth: 1))
    }
}

/// A menu of lists, folders as submenus: where a new to-do goes, or where to move one.
private struct ListChoices: View {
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

private struct BoardColumn: View {
    let stage: TaskStage
    let cards: [BoardCard]
    let lists: [BoardList]
    let targets: [BoardList]
    let target: BoardList?
    let isFiltered: Bool
    let olderDone: Int
    @Binding var showsAllDone: Bool
    let onTarget: (TaskSource) -> Void

    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SectionLabel(text: stage.label)
                Text("\(cards.count)")
                    .font(Theme.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkFaint)
                    .accessibilityIdentifier("board.\(stage.rawValue).count")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 8)

            if stage != .done, let target {
                NewCardRow(stage: stage, target: target, targets: targets, onTarget: onTarget) { text in
                    store.editTasks(in: target.source) { tasks in
                        let task = tasks.addTask(text)
                        tasks.setStage(stage, id: task.id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            ScrollView(.vertical) {
                LazyVStack(spacing: 8) {
                    ForEach(cards) { card in
                        CardView(card: card, lists: lists) { setStage($0, card.id) }
                            .draggable(CardDrag(boardCardID: card.id))
                    }
                    if cards.isEmpty {
                        Text(emptyText)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.inkFaint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 6)
                    }
                    if stage == .done, olderDone > 0 || showsAllDone {
                        Button(showsAllDone ? "Show the last \(BoardView.doneDays) days only" : "Show \(olderDone) older") {
                            showsAllDone.toggle()
                        }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("board.olderDone")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(isTargeted ? Theme.selection : Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
            .strokeBorder(isTargeted ? Theme.accent : Theme.hairline, lineWidth: 1))
        .contentShape(Rectangle())
        .dropDestination(for: CardDrag.self) { drags, _ in
            drags.forEach { setStage(stage, $0.boardCardID) }
            return !drags.isEmpty
        } isTargeted: { isTargeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stage.label)
        .accessibilityIdentifier("board.\(stage.rawValue)")
    }

    /// Looks the task up among all lists: a dropped card comes from another column.
    private func setStage(_ stage: TaskStage, _ id: UUID) {
        guard let list = lists.first(where: { $0.tasks.contains { $0.id == id } }) else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            store.editTasks(in: list.source) { $0.setStage(stage, id: id, on: appState.today) }
        }
    }

    private var emptyText: String {
        if isFiltered { return "Nothing here with this filter." }
        return switch stage {
        case .todo: "All clear. Add a to-do above."
        case .doing: "Drag a card here when you start on it."
        case .done: olderDone > 0 ? "Nothing finished in the last \(BoardView.doneDays) days." : "Finished to-dos land here."
        }
    }
}

/// Type and press Return. The line under it says which list the to-do goes to.
private struct NewCardRow: View {
    let stage: TaskStage
    let target: BoardList
    let targets: [BoardList]
    let onTarget: (TaskSource) -> Void
    let onAdd: (String) -> Void

    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.inkFaint)
                    .accessibilityHidden(true)
                TextField("", text: $draft, prompt: Text("Add a to-do…").foregroundStyle(Theme.inkFaint))
                    .textFieldStyle(.plain)
                    .font(Theme.eventLabel)
                    .foregroundStyle(Theme.ink)
                    .focused($focused)
                    .onSubmit(submit)
                    .accessibilityLabel("Add to \(stage.label)")
                    .accessibilityIdentifier("board.\(stage.rawValue).add")
            }
            if focused || !draft.isEmpty {
                Menu {
                    ListChoices(lists: targets, current: target.source, onSelect: onTarget)
                } label: {
                    HStack(spacing: 4) {
                        Text("in \(target.title)").lineLimit(1)
                        if targets.count > 1 {
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        }
                    }
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .disabled(targets.count < 2)
                .padding(.leading, 18)
                .accessibilityLabel("Goes in \(target.title)")
                .accessibilityIdentifier("board.\(stage.rawValue).target")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(Theme.hairlineStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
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
    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var task: TaskItem { card.task }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Button { onStage(task.isDone ? .todo : .done) } label: {
                CheckCircle(done: task.isDone, emphasized: hovering)
            }
            .buttonStyle(.plain)
            .help(task.isDone ? "Mark as not done" : "Mark as done")
            .accessibilityLabel(task.isDone ? "Done" : "Not done")
            .accessibilityIdentifier("board.check.\(task.text)")

            VStack(alignment: .leading, spacing: 5) {
                if editing {
                    TextField("", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Theme.eventLabel)
                        .foregroundStyle(Theme.ink)
                        .focused($focused)
                        .onSubmit(commit)
                        .onExitCommand { editing = false }
                        .onAppear { focused = true }
                        .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                        .accessibilityLabel("To-do")
                        .accessibilityIdentifier("board.edit")
                } else {
                    Text(task.text)
                        .font(Theme.eventLabel)
                        .foregroundStyle(task.isDone ? Theme.inkFaint : Theme.ink)
                        .strikethrough(task.isDone, color: Theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("board.card.\(task.text)")
                }
                Button(action: open) {
                    HStack(spacing: 4) {
                        Image(systemName: sourceSymbol).font(.system(size: 9, weight: .medium))
                        Text(card.listTitle).lineLimit(1)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.inkMuted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(card.listTitle)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let next = nextStage {
                Button { onStage(next) } label: {
                    Image(systemName: next == .doing ? "arrow.right" : "arrow.left")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.inkMuted)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0)
                .help("Move to \(next.label)")
                .accessibilityLabel("Move to \(next.label)")
                .accessibilityIdentifier("board.step.\(task.text)")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(hovering ? Theme.hairlineStrong : Theme.hairline, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: startEditing)
        .contextMenu {
            ForEach(TaskStage.allCases.filter { $0 != task.stage }) { stage in
                Button("Move to \(stage.label)") { onStage(stage) }
            }
            Divider()
            Button("Edit") { startEditing() }
            Menu("Move to List") {
                ListChoices(lists: lists, current: card.source) { store.moveTask(task.id, from: card.source, to: $0) }
            }
            Button("Open \(card.listTitle)", action: open)
            Divider()
            Button("Delete", role: .destructive) {
                withAnimation(.easeOut(duration: 0.15)) {
                    store.editTasks(in: card.source) { $0.remove(id: task.id) }
                }
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    /// The one-click move beside the check circle: start it, or put it back.
    private var nextStage: TaskStage? {
        switch task.stage {
        case .todo: .doing
        case .doing: .todo
        case .done: nil
        }
    }

    private var sourceSymbol: String {
        switch card.source {
        case .day: ViewMode.day.symbol
        case .week: ViewMode.week.symbol
        case .project: ViewMode.projects.symbol
        }
    }

    private func startEditing() {
        draft = task.text
        editing = true
    }

    /// Keeps the old words when the new ones are blank.
    private func commit() {
        guard editing else { return }
        editing = false
        let text = draft.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        store.editTasks(in: card.source) { $0.setText(text, id: task.id) }
    }

    private func open() {
        switch card.source {
        case .project(let id): appState.showProjects(selecting: id)
        case .day(let date):
            appState.showPartner(nil)
            appState.showDay(date)
        case .week:
            // The week's list sits beside the day's on the Day page.
            appState.showPartner(nil)
            appState.showDay(appState.today)
        }
    }
}
