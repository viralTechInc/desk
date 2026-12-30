import SwiftUI

/// The pop-up a to-do opens in, from any page. A sheet, so the window behind dims and gets no
/// keys; Esc, the X or a click outside closes it.
struct TaskSheet: View {
    let open: AppState.OpenTask
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store

    var body: some View {
        let lists = store.boardLists(today: appState.today)
        // Sync or undo can move a to-do to another list, or remove it, while it's open.
        let source = store.task(open.id, in: open.source) != nil ? open.source
            : lists.first { $0.tasks.contains { $0.id == open.id } }?.source
        Group {
            if let source {
                TaskDetail(id: open.id, source: source, lists: lists) { close() }
            } else {
                Color.clear.frame(height: 200).onAppear { close() }
            }
        }
        .frame(width: 640)
        .background(Theme.surface)
    }

    /// Only if this one is still the open one: another may have replaced it.
    private func close() {
        if appState.openTask?.id == open.id { appState.openTask = nil }
    }
}

/// Everything about one to-do: its words, notes, column, list, due day, flag, the day or week
/// it's planned for, and the email or meeting it came from. Edits are saved as they're made,
/// like everywhere in Desk.
struct TaskDetail: View {
    let id: UUID
    let source: TaskSource
    let lists: [BoardList]
    let onClose: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Environment(MailStore.self) private var mail: MailStore?
    @State private var title = ""
    @State private var picking: Picking?
    @State private var missingLink: String?
    @State private var dismissal = SheetDismissal()

    private enum Picking: Identifiable { case due, plan; var id: Self { self } }

    var body: some View {
        if let task = store.task(id, in: source) {
            VStack(alignment: .leading, spacing: 0) {
                bar(task)
                TextField("", text: $title, prompt: Text("To-do").foregroundStyle(Theme.inkFaint), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1...4)
                    .accessibilityLabel("To-do")
                    .accessibilityIdentifier("task.title")
                    .padding(.top, 14)
                    .padding(.bottom, 12)
                // The keyboard starts here: opening a to-do is mostly to write something down.
                NotesEditor(text: Binding(get: { store.task(id, in: source)?.notes ?? "" },
                                          set: { text in store.updateTask(id, in: source) { $0.notes = text.isEmpty ? nil : text } }),
                            hint: "Notes: context, links, next steps…", focusToken: 1, accessibilityLabel: "Notes", isRuled: false)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .frame(height: 210)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surfaceRaised))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                fields(task)
                    .padding(.top, 16)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 20)
            .background(WindowReader { dismissal.attach(to: $0) })
            .onAppear {
                title = task.text
                dismissal.onDismiss = { if picking != nil { picking = nil } else { onClose() } }
            }
            .onDisappear { dismissal.detach() }
            // Blank words are never saved: that would remove the to-do.
            .onChange(of: title) { _, new in
                let text = new.replacingOccurrences(of: "\n", with: " ")
                guard !text.trimmingCharacters(in: .whitespaces).isEmpty, text != task.text else { return }
                store.editTasks(in: source) { $0.setText(text, id: id) }
            }
            .onChange(of: task.text) { _, new in
                if new != title.replacingOccurrences(of: "\n", with: " ") { title = new }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("task.detail")
        }
    }

    // MARK: Top bar

    private func bar(_ task: TaskItem) -> some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(TaskStage.allCases) { stage in
                    Toggle(stage.label, isOn: Binding(get: { task.stage == stage }, set: { _ in setStage(stage) }))
                }
            } label: {
                HStack(spacing: 6) {
                    StageIcon(stage: task.stage, size: 12)
                    Text(task.stage.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink)
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Theme.inkMuted)
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Capsule().fill(Theme.color(task.stage).opacity(0.14)))
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Column: \(task.stage.label)")
            .accessibilityIdentifier("task.column")
            Spacer(minLength: 0)
            Button {
                store.editTasks(in: source) { $0.remove(id: id) }
                onClose()
            } label: { Image(systemName: "trash") }
                .buttonStyle(IconButtonStyle())
                .help("Delete to-do")
                .accessibilityLabel("Delete to-do")
            Button(action: onClose) { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle())
                .help("Close (Esc)")
                .accessibilityLabel("Close")
                .accessibilityIdentifier("task.close")
        }
    }

    // MARK: Fields

    private func fields(_ task: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 16) {
            field("List") {
                Menu {
                    ListChoices(lists: lists, current: source, onSelect: move)
                    Divider()
                    Button("Open \(listTitle)", action: openList)
                } label: { value(listTitle, symbol: listSymbol) }
                    .fieldMenu()
                    .accessibilityIdentifier("task.list")
            }
            field("Planned for") {
                Menu {
                    PlanChoices(source: source, plan: task.plan) { plan(for: $0) }
                    Divider()
                    Button("Pick a Day…") { picking = .plan }
                } label: { value(planTitle(task), symbol: "sun.max", isSet: plan(task) != nil) }
                    .fieldMenu()
                    .popover(isPresented: isPicking(.plan), arrowEdge: .bottom) {
                        DayPicker(day: planDay(task)) { day in
                            picking = nil
                            plan(for: .day(day))
                        }
                    }
                    .accessibilityIdentifier("task.plan")
            }
            }
            HStack(spacing: 16) {
            field("Due") {
                HStack(spacing: 2) {
                    Button { picking = .due } label: {
                        value(task.dueDate.map(near) ?? "None", symbol: "calendar", isSet: task.due != nil,
                              color: task.isOverdue(today: appState.today) ? Theme.danger : nil)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: isPicking(.due), arrowEdge: .bottom) {
                        DayPicker(day: task.dueDate) { day in
                            store.updateTask(id, in: source) { $0.dueDate = day }
                            picking = nil
                        }
                    }
                    .accessibilityIdentifier("task.due")
                    if task.due != nil {
                        Button { store.updateTask(id, in: source) { $0.due = nil } } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.inkFaint)
                                .frame(width: 18, height: 18).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Remove the due day")
                        .accessibilityLabel("Remove the due day")
                    }
                }
            }
            field("Flag") {
                Menu { FlagChoices(current: task.priority) { flag in store.updateTask(id, in: source) { $0.priority = flag } } } label: {
                    value(task.priority?.label ?? "None", symbol: task.priority?.symbol ?? "flag", isSet: task.priority != nil,
                          iconColor: task.priority.map(Theme.color))
                }
                .fieldMenu()
                .accessibilityIdentifier("task.flag")
            }
            }
            if let link = task.mail {
                field("From") {
                    Button { openMail(link) } label: { value(link.subject, symbol: "envelope", color: Theme.accent) }
                        .buttonStyle(.plain)
                        .help("Open this email")
                }
            }
            if let link = task.meeting {
                field("From") {
                    Button { openMeeting(link) } label: { value(link.title, symbol: "waveform", color: Theme.accent) }
                        .buttonStyle(.plain)
                        .help("Open this meeting")
                }
            }
            if let missingLink {
                Text(missingLink).font(Theme.caption).foregroundStyle(Theme.inkMuted).padding(.leading, 90)
            }
            if task.isDone, let at = task.doneAt {
                field("Finished") {
                    Text(at.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 12.5)).foregroundStyle(Theme.inkMuted)
                        .padding(.horizontal, 6)
                }
            }
        }
    }

    private func field(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0) {
            Text(name)
                .font(.system(size: 12))
                .foregroundStyle(Theme.inkMuted)
                .frame(width: 84, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 27)
    }

    private func value(_ text: String, symbol: String, isSet: Bool = true, color: Color? = nil, iconColor: Color? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(iconColor ?? color ?? Theme.inkMuted)
                .frame(width: 14)
            Text(text).lineLimit(1).truncationMode(.tail)
        }
        .font(.system(size: 12.5, weight: isSet ? .medium : .regular))
        .foregroundStyle(color ?? (isSet ? Theme.ink : Theme.inkFaint))
        .padding(.horizontal, 6)
        .frame(height: 25)
        .contentShape(Rectangle())
        .hoverWash()
    }

    // MARK: Values

    private func isPicking(_ what: Picking) -> Binding<Bool> {
        Binding(get: { picking == what }, set: { if !$0, picking == what { picking = nil } })
    }

    private func near(_ day: LocalDate) -> String { appState.calendar.nearDayString(day, today: appState.today) }

    /// A day or week list is itself the plan of the tasks on it.
    private func plan(_ task: TaskItem) -> TaskPlan? {
        switch source {
        case .day(let day): .day(day)
        case .week(let week): .week(week)
        case .project: task.plan
        }
    }

    private func planDay(_ task: TaskItem) -> LocalDate? {
        if case .day(let day)? = plan(task) { return day }
        return nil
    }

    private func planTitle(_ task: TaskItem) -> String {
        switch plan(task) {
        case .day(let day): near(day)
        case .week(let week): appState.calendar.nearWeekString(week, today: appState.today)
        case nil: "Any time"
        }
    }

    private var listTitle: String {
        if let list = lists.first(where: { $0.source == source }) { return list.title }
        return switch source {
        case .day(let day): near(day)
        case .week(let week): appState.calendar.nearWeekString(week, today: appState.today)
        case .project(let id): store.projectRecord(id)?.displayTitle ?? "Project"
        }
    }

    private var listSymbol: String {
        switch source {
        case .day: ViewMode.day.symbol
        case .week: ViewMode.week.symbol
        case .project: ViewMode.projects.symbol
        }
    }

    // MARK: Actions

    /// The pop-up follows the to-do to its new list.
    private func move(to target: TaskSource) {
        store.moveTask(id, from: source, to: target)
        follow(target)
    }

    private func plan(for plan: TaskPlan?) { follow(store.planTask(id, in: source, for: plan)) }

    private func follow(_ target: TaskSource) {
        if appState.openTask?.id == id, store.task(id, in: target) != nil { appState.openTask?.source = target }
    }

    private func setStage(_ stage: TaskStage) {
        withAnimation(.easeOut(duration: 0.18)) {
            store.editTasks(in: source) { $0.setStage(stage, id: id, on: appState.today) }
        }
    }

    private func openList() {
        switch source {
        case .project(let id): appState.showProjects(selecting: id)
        case .day(let date):
            appState.showPartner(nil)
            appState.showDay(date)
        case .week(let start):
            // The week's list sits beside the day's on the Day page.
            appState.showPartner(nil)
            appState.showDay(max(start, appState.today))
        }
    }

    private func openMail(_ link: TaskMailLink) {
        let key = MessageKey(account: link.account, id: link.id)
        guard mail?.message(key) != nil else {
            missingLink = "This email isn't on this Mac any more."
            return
        }
        appState.showInbox(selecting: key)
    }

    private func openMeeting(_ link: TaskMeetingLink) {
        guard store.meetingRecords().contains(where: { $0.id == link.id }) else {
            missingLink = "This meeting isn't on this Mac."
            return
        }
        appState.showMeetings(selecting: link.id)
    }
}

// MARK: - Closing

/// Closes a sheet on Esc and on a click in the dimmed window behind it, which SwiftUI's sheets
/// don't do. An open menu or popover has its own window and takes both first.
@MainActor
private final class SheetDismissal {
    var onDismiss: () -> Void = {}
    private weak var window: NSWindow?
    private var monitor: Any?

    func attach(to window: NSWindow) {
        self.window = window
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            nonisolated(unsafe) let event = event
            return MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
    }

    func detach() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let window, let parent = window.sheetParent else { return false }
        if event.type == .keyDown {
            guard event.window === window, event.keyCode == 53 else { return false }
            // Esc first ends an accent or input-method composition.
            if let text = window.firstResponder as? NSTextView, text.hasMarkedText() { return false }
            onDismiss()
            return true
        }
        // The title bar still moves the window.
        guard event.window === parent, parent.contentLayoutRect.contains(event.locationInWindow) else { return false }
        onDismiss()
        return true
    }
}

// MARK: - Menus

struct FlagChoices: View {
    let current: TaskFlag?
    let onSelect: (TaskFlag?) -> Void

    var body: some View {
        ForEach(TaskFlag.allCases) { flag in
            Toggle(flag.label, isOn: Binding(get: { current == flag }, set: { _ in onSelect(flag) }))
        }
        Divider()
        Toggle("None", isOn: Binding(get: { current == nil }, set: { _ in onSelect(nil) }))
    }
}

/// Quick days and weeks. A project's task can also have no plan; one on a day or week list is
/// always on one.
struct PlanChoices: View {
    let source: TaskSource
    let plan: TaskPlan?
    let onSelect: (TaskPlan?) -> Void
    @Environment(AppState.self) private var appState

    var body: some View {
        let calendar = appState.calendar, today = appState.today
        choice("Today", .day(today))
        choice("Tomorrow", .day(calendar.adding(days: 1, to: today)))
        choice("This Week", .week(calendar.startOfWeek(containing: today)))
        choice("Next Week", .week(calendar.adding(weeks: 1, to: calendar.startOfWeek(containing: today))))
        if case .project = source {
            Divider()
            Toggle("Any Time", isOn: Binding(get: { plan == nil }, set: { _ in onSelect(nil) }))
        }
    }

    private func choice(_ label: String, _ value: TaskPlan) -> some View {
        Toggle(label, isOn: Binding(get: { isCurrent(value) }, set: { _ in onSelect(value) }))
    }

    private func isCurrent(_ value: TaskPlan) -> Bool {
        switch (source, value) {
        case (.day(let a), .day(let b)), (.week(let a), .week(let b)): a == b
        case (.project, .week(let b)):
            if case .week(let a)? = plan { appState.calendar.startOfWeek(containing: a) == b } else { false }
        case (.project, _): plan == value
        default: false
        }
    }
}

/// A month to pick a day from.
struct DayPicker: View {
    let day: LocalDate?
    let onPick: (LocalDate) -> Void
    @Environment(AppState.self) private var appState

    var body: some View {
        let calendar = appState.calendar
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 2) {
                quick("Today", appState.today)
                quick("Tomorrow", calendar.adding(days: 1, to: appState.today))
                quick("In a week", calendar.adding(days: 7, to: appState.today))
            }
            DatePicker("Day", selection: Binding(get: { calendar.noon(day ?? appState.today) },
                                                 set: { onPick(calendar.localDate(from: $0)) }),
                       displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .environment(\.calendar, calendar.calendar)
        }
        .padding(12)
    }

    private func quick(_ label: String, _ day: LocalDate) -> some View {
        Button(label) { onPick(day) }.buttonStyle(QuietButtonStyle())
    }
}

// MARK: - Chips

extension TaskFlag {
    var symbol: String { self == .urgent ? "light.beacon.max.fill" : "flag.fill" }
}

/// The details a card or row shows at a glance; nothing when the task has none.
struct TaskChips: View {
    let task: TaskItem
    let source: TaskSource
    /// Rows already sit on their day or beside their project, so they leave the plan out.
    var showsPlan = true
    @Environment(AppState.self) private var appState

    var body: some View {
        let calendar = appState.calendar, today = appState.today
        let plan = showsPlan ? planText : nil
        if task.due != nil || plan != nil || task.hasNotes || task.priority != nil || task.mail != nil || task.meeting != nil {
            ChipFlow {
                if let due = task.dueDate {
                    chip("calendar", calendar.nearDayString(due, today: today), color: task.isOverdue(today: today) ? Theme.danger : nil)
                        .accessibilityLabel("Due \(calendar.nearDayString(due, today: today))")
                }
                if let plan { chip("sun.max", plan).accessibilityLabel("Planned for \(plan)") }
                if let flag = task.priority {
                    chip(flag.symbol, iconColor: Theme.color(flag)).help("Flag: \(flag.label)").accessibilityLabel("Flag \(flag.label)")
                }
                if task.hasNotes { chip("note.text").help("Has notes").accessibilityLabel("Has notes") }
                if task.mail != nil { chip("envelope").help("From an email").accessibilityLabel("From an email") }
                if task.meeting != nil { chip("waveform").help("From a meeting").accessibilityLabel("From a meeting") }
            }
        }
    }

    private var planText: String? {
        guard case .project = source, !task.isDone else { return nil }
        let calendar = appState.calendar, today = appState.today
        return switch task.plan {
        case .day(let day): calendar.nearDayString(max(day, today), today: today)
        case .week(let day): calendar.nearWeekString(max(day, today), today: today)
        case nil: nil
        }
    }

    private func chip(_ symbol: String, _ text: String? = nil, color: Color? = nil, iconColor: Color? = nil) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .medium)).foregroundStyle(iconColor ?? color ?? Theme.inkMuted)
            if let text { Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1) }
        }
        .foregroundStyle(color ?? Theme.inkMuted)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill((color ?? Theme.ink).opacity(color == nil ? 0.055 : 0.12)))
        .fixedSize()
        .accessibilityElement(children: .ignore)
    }
}

/// Lays chips in a row, wrapping onto the next when the card is narrow.
private struct ChipFlow: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity) { _, _ in }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = place(subviews, width: bounds.width) { view, point in
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat, _ put: (LayoutSubview, CGPoint) -> Void) -> CGSize {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            put(view, CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: widest, height: y + rowHeight)
    }
}

// MARK: - Small helpers

private struct HoverWash: ViewModifier {
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovering ? Theme.hairline.opacity(0.7) : .clear))
            .onHover { hovering = $0 }
    }
}

extension View {
    fileprivate func hoverWash() -> some View { modifier(HoverWash()) }
    /// A menu that looks like the plain value it changes.
    fileprivate func fieldMenu() -> some View {
        menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }
}
