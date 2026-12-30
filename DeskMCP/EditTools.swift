import Foundation

// The tools that change the planner. Each one edits `session.doc` the way the app's own
// `PlannerStore` would; `Planner.edit` turns the difference into this device's write.

// MARK: - Finding and changing things

enum TaskHome: Equatable {
    case day(LocalDate)
    case week(LocalDate)
    case project(UUID)
}

extension Session {
    func label(_ home: TaskHome) -> String {
        switch home {
        case .day(let date): "day \(date.isoString)"
        case .week(let start): "week of \(start.isoString)"
        case .project(let id): "project “\(doc.projects.first { $0.id == id }?.displayTitle ?? "?")”"
        }
    }

    func tasks(in home: TaskHome) -> [TaskItem] {
        switch home {
        case .day(let date): doc.pages.first { $0.date == date }?.tasks ?? []
        case .week(let start): doc.weeks.first { $0.weekStart == start }?.tasks ?? []
        case .project(let id): doc.projects.first { $0.id == id }?.tasks ?? []
        }
    }

    func setTasks(_ tasks: [TaskItem], in home: TaskHome) {
        let kept = tasks.trimmedForStorage
        switch home {
        case .day(let date): editPage(date) { $0.tasks = kept }
        case .week(let start): editWeek(start) { $0.tasks = kept }
        case .project(let id): editProject(id) { $0.tasks = kept }
        }
    }

    func editPage(_ date: LocalDate, _ change: (inout PageRecord) -> Void) {
        if let i = doc.pages.firstIndex(where: { $0.date == date }) {
            change(&doc.pages[i])
            doc.pages[i].updatedAt = now
        } else {
            var page = PageRecord(date: date, priorities: [], brainDump: "", createdAt: now, updatedAt: now)
            change(&page)
            doc.pages.append(page)
        }
    }

    func editWeek(_ start: LocalDate, _ change: (inout WeekRecord) -> Void) {
        if let i = doc.weeks.firstIndex(where: { $0.weekStart == start }) {
            change(&doc.weeks[i])
            doc.weeks[i].updatedAt = now
        } else {
            var week = WeekRecord(weekStart: start, intentions: [], updatedAt: now)
            change(&week)
            doc.weeks.append(week)
        }
    }

    func editProject(_ id: UUID, _ change: (inout ProjectRecord) -> Void) {
        guard let i = doc.projects.firstIndex(where: { $0.id == id }) else { return }
        change(&doc.projects[i])
        doc.projects[i].updatedAt = now
    }

    func findTask(_ id: UUID) throws -> (home: TaskHome, task: TaskItem) {
        for page in doc.pages { if let t = page.tasks.first(where: { $0.id == id }) { return (.day(page.date), t) } }
        for week in doc.weeks { if let t = week.tasks.first(where: { $0.id == id }) { return (.week(week.weekStart), t) } }
        for project in doc.projects { if let t = project.tasks.first(where: { $0.id == id }) { return (.project(project.id), t) } }
        throw ToolError("There is no task with that id. It may have been deleted or changed on another device; read the list again.")
    }

    /// The list named by “date”, “week” or “project_id” (only one of them).
    func home(from a: Args) throws -> TaskHome? {
        var homes: [TaskHome] = []
        if let date = try a.date("date", self) { homes.append(.day(date)) }
        if let day = try a.date("week", self) { homes.append(.week(calendar.startOfWeek(containing: day))) }
        if let id = try a.uuid("project_id") {
            guard doc.projects.contains(where: { $0.id == id }) else { throw ToolError("There is no project with that id.") }
            homes.append(.project(id))
        }
        guard homes.count <= 1 else { throw ToolError("Give only one of “date”, “week” and “project_id”.") }
        return homes.first
    }

    func project(_ a: Args, _ key: String = "project_id") throws -> ProjectRecord {
        let id = try a.requireUUID(key)
        guard let project = doc.projects.first(where: { $0.id == id }) else { throw ToolError("There is no project with that id.") }
        return project
    }

    func folder(_ a: Args, _ key: String = "folder_id") throws -> FolderRecord {
        let id = try a.requireUUID(key)
        guard let folder = doc.folders.first(where: { $0.id == id }) else { throw ToolError("There is no folder with that id.") }
        return folder
    }

    func nextProjectOrder(in folder: UUID?, except id: UUID? = nil) -> Int {
        (doc.projects.filter { $0.folderID == folder && $0.id != id }.map(\.sortOrder).max() ?? -1) + 1
    }

    static func trimmedRows(_ rows: [String]) -> [String] {
        var r = rows.map { $0.replacingOccurrences(of: "\n", with: " ") }
        while let last = r.last, last.trimmingCharacters(in: .whitespaces).isEmpty { r.removeLast() }
        return r
    }

    static func appending(_ addition: String, to text: String) -> String {
        text.isEmpty ? addition : text + (text.hasSuffix("\n") ? "" : "\n") + addition
    }
}

/// A block as the AI names it: “single:<id>”, “rule:<id>:<yyyymmdd>” (one day of a routine)
/// or “rule:<id>” (the routine itself).
enum BlockRef {
    case single(UUID)
    case routine(UUID, day: LocalDate?)

    init(_ text: String) throws {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map(String.init)
        if parts.count == 2, parts[0] == "single", let id = UUID(uuidString: parts[1]) {
            self = .single(id)
        } else if parts.count == 2, parts[0] == "rule", let id = UUID(uuidString: parts[1]) {
            self = .routine(id, day: nil)
        } else if parts.count == 3, parts[0] == "rule", let id = UUID(uuidString: parts[1]), let key = Int(parts[2]), let day = LocalDate(key: key) {
            self = .routine(id, day: day)
        } else {
            throw ToolError("“block_id” must be a block id as desk_get_days gives it (single:… or rule:…). Got: \(text)")
        }
    }
}

// MARK: - The tools

@MainActor
enum EditTools {
    static let all: [Tool] = [
        addTask, updateTask, deleteTask, setDay, setWeek,
        createBlock, updateBlock, deleteBlock,
        createProject, updateProject, deleteProject, createFolder, renameFolder, deleteFolder,
        addHabit, renameHabit, removeHabit, checkHabit, undoEdit,
    ]

    private static let listProps: JSON = [
        "date": Prop.text("Put it on this day's task list. " + Prop.day),
        "week": Prop.text("Put it on the week page of the week containing this day."),
        "project_id": Prop.text("Put it on this project's task list."),
    ]

    // MARK: Tasks

    static let addTask = Tool(
        "desk_add_task", "Add a task", .edit,
        "Adds a task to a day's list, a week's list or a project. With none of “date”, “week” and “project_id” it goes on today.",
        listProps.merging(["text": Prop.text("The task."), "done": Prop.flag("Add it already checked off. Defaults to false.")]) { a, _ in a },
        required: ["text"]) { a, s in
        let text = try a.require("text").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let home = try s.home(from: a) ?? .day(s.today)
        var task = TaskItem(text: text)
        if try a.bool("done") == true { check(&task, true, in: home, s) }
        s.setTasks(s.tasks(in: home) + [task], in: home)
        s.summary = "Added task “\(text)” to \(s.label(home))"
        return ["task": s.json(task), "in": s.label(home)]
    }

    private static func check(_ task: inout TaskItem, _ done: Bool, in home: TaskHome, _ s: Session) {
        task.isDone = done
        task.doneAt = done ? s.now : nil
        task.isDoing = nil
        task.column = nil
        // A finished task stays on the day it was finished.
        if case .day(let date) = home { task.doneOn = done ? date.key : nil } else { task.doneOn = done ? s.today.key : nil }
    }

    static let updateTask = Tool(
        "desk_update_task", "Change a task", .edit,
        "Rewords a task, checks it off or back on, or moves it to another list (give “date”, “week” or “project_id” to move it).",
        listProps.merging(["task_id": Prop.text("The task's id."), "text": Prop.text("New wording."),
                           "done": Prop.flag("true checks it off, false unchecks it.")]) { a, _ in a },
        required: ["task_id"]) { a, s in
        let id = try a.requireUUID("task_id")
        var (home, task) = try s.findTask(id)
        var did: [String] = []
        if let text = try a.string("text")?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces), text != task.text {
            guard !text.isEmpty else { throw ToolError("A task can’t be blank. Use desk_delete_task to remove it.") }
            task.text = text
            did.append("reworded")
        }
        let target = try s.home(from: a)
        if let done = try a.bool("done"), done != task.isDone {
            check(&task, done, in: target ?? home, s)
            did.append(done ? "checked off" : "unchecked")
        }
        if let target, target != home {
            s.setTasks(s.tasks(in: home).filter { $0.id != id }, in: home)
            s.setTasks(s.tasks(in: target) + [task], in: target)
            did.append("moved to \(s.label(target))")
            home = target
        } else {
            s.setTasks(s.tasks(in: home).map { $0.id == id ? task : $0 }, in: home)
        }
        s.summary = "Task “\(task.text)” in \(s.label(home)): \(did.isEmpty ? "no change" : did.joined(separator: ", "))"
        return ["task": s.json(task), "in": s.label(home)]
    }

    static let deleteTask = Tool(
        "desk_delete_task", "Delete a task", .destructive,
        "Removes a task from its list. To mark a task finished, use desk_update_task with done instead.",
        ["task_id": Prop.text("The task's id.")], required: ["task_id"]) { a, s in
        let id = try a.requireUUID("task_id")
        let (home, task) = try s.findTask(id)
        s.setTasks(s.tasks(in: home).filter { $0.id != id }, in: home)
        s.summary = "Deleted task “\(task.text)” from \(s.label(home))"
        return ["deleted": s.json(task), "from": s.label(home)]
    }

    // MARK: Pages

    static let setDay = Tool(
        "desk_set_day", "Write on a day's page", .edit,
        "Sets a day's top priorities and brain dump. “priorities” and “brain_dump” replace what is there, so read the day first; “add_to_brain_dump” only adds lines at the end and is the safe way to add a note.",
        ["date": Prop.text(Prop.day + " Defaults to today."),
         "priorities": Prop.list("The day's top priorities, most important first. Replaces the list."),
         "brain_dump": Prop.text("The whole brain dump. Replaces the text."),
         "add_to_brain_dump": Prop.text("Text to add at the end of the brain dump.")]) { a, s in
        let date = try a.date("date", s) ?? s.today
        var did: [String] = []
        if let priorities = try a.strings("priorities") {
            s.editPage(date) { $0.priorities = Session.trimmedRows(priorities) }
            did.append("set priorities")
        }
        if let text = try a.string("brain_dump") {
            s.editPage(date) { $0.brainDump = text }
            did.append("replaced brain dump")
        }
        if let more = try a.string("add_to_brain_dump"), !more.isEmpty {
            s.editPage(date) { $0.brainDump = Session.appending(more, to: $0.brainDump) }
            did.append("added to brain dump")
        }
        guard !did.isEmpty else { throw ToolError("Give “priorities”, “brain_dump” or “add_to_brain_dump”.") }
        s.summary = "Day \(date.isoString): \(did.joined(separator: ", "))"
        return s.dayJSON(date, blocks: nil)
    }

    static let setWeek = Tool(
        "desk_set_week", "Write on a week's page", .edit,
        "Sets a week's intentions (three at most), its brain dump and its review. “intentions” and “brain_dump” replace what is there; “add_to_brain_dump” only adds at the end. In “review”, only the answers given are changed.",
        ["date": Prop.text("Any day of the week. " + Prop.day + " Defaults to today."),
         "intentions": Prop.list("The week's intentions, three at most. Replaces the list."),
         "brain_dump": Prop.text("The whole week brain dump. Replaces the text."),
         "add_to_brain_dump": Prop.text("Text to add at the end of the week brain dump."),
         "review": [
            "type": "object",
            "description": "The weekly review. Answers by question: wins (what went well), friction (what didn't go as planned, and why), learned (about how you work), drop (what to stop or hand off), focus (what would make next week a success), schedule (what should get time on the calendar). Also energy (1 to 5) and completed (true or false).",
            "properties": [
                "wins": ["type": "string"], "friction": ["type": "string"], "learned": ["type": "string"], "drop": ["type": "string"],
                "focus": ["type": "string"], "schedule": ["type": "string"], "energy": ["type": "integer"], "completed": ["type": "boolean"],
            ] as JSON,
         ] as JSON]) { a, s in
        let start = s.calendar.startOfWeek(containing: try a.date("date", s) ?? s.today)
        var did: [String] = []
        if let intentions = try a.strings("intentions") {
            let rows = Session.trimmedRows(intentions)
            guard rows.count <= SyncReplica.intentionRows else { throw ToolError("A week has three intentions at most.") }
            s.editWeek(start) { $0.intentions = rows }
            did.append("set intentions")
        }
        if let text = try a.string("brain_dump") {
            s.editWeek(start) { $0.brainDump = text }
            did.append("replaced brain dump")
        }
        if let more = try a.string("add_to_brain_dump"), !more.isEmpty {
            s.editWeek(start) { $0.brainDump = Session.appending(more, to: $0.brainDump) }
            did.append("added to brain dump")
        }
        if let given = try a.object("review") {
            let fields = Args(raw: given)
            var review = s.doc.weeks.first { $0.weekStart == start }?.review ?? WeekReview(updatedAt: s.now)
            for question in WeekReview.allQuestions {
                if let answer = try fields.string(question.id) { review.setAnswer(answer, for: question.id, now: s.now) }
            }
            if fields.raw["energy"] is NSNull {
                review.energy = nil
            } else if let energy = try fields.int("energy") {
                guard (1...5).contains(energy) else { throw ToolError("“energy” goes from 1 to 5.") }
                review.energy = energy
            }
            if let completed = try fields.bool("completed") { review.completedAt = completed ? (review.completedAt ?? s.now) : nil }
            review.updatedAt = s.now
            s.editWeek(start) { $0.review = review.isEmpty ? nil : review }
            did.append("updated review")
        }
        guard !did.isEmpty else { throw ToolError("Give “intentions”, “brain_dump”, “add_to_brain_dump” or “review”.") }
        s.summary = "Week of \(start.isoString): \(did.joined(separator: ", "))"
        return s.weekJSON(start)
    }

    // MARK: Blocks

    private static let blockProps: JSON = [
        "title": Prop.text("What the block is for."),
        "start": Prop.text("Start. " + Prop.time), "end": Prop.text("End. " + Prop.time),
        "category": Prop.choice("The block's colour group.", Prop.categories),
        "note": Prop.text("A note on the block."),
    ]

    static let createBlock = Tool(
        "desk_create_block", "Add a time block", .edit,
        "Blocks out time on a day. With “repeat_on” it becomes a weekly routine starting that day. Check the day's blocks first (desk_get_days) so it does not land on top of another one unasked.",
        blockProps.merging(["date": Prop.text(Prop.day), "repeat_on": Prop.list("Makes it a routine on these weekdays: mon, tue, wed, thu, fri, sat, sun.")]) { a, _ in a },
        required: ["date", "title", "start", "end"]) { a, s in
        guard let date = try a.date("date", s), let start = try a.minutes("start"), let end = try a.minutes("end") else {
            throw ToolError("“date”, “start” and “end” are required.")
        }
        guard end > start else { throw ToolError("“end” must be after “start”.") }
        let time = TimeRules.normalized(start: start, end: end)
        let title = try a.require("title").trimmingCharacters(in: .whitespacesAndNewlines)
        let category = try a.category("category") ?? .work
        let note = try a.string("note") ?? ""
        let range = date...s.calendar.adding(days: 7, to: date)
        if let weekdays = try a.weekdays("repeat_on"), !weekdays.isEmpty {
            let rule = RuleRecord(id: UUID(), title: title, category: category, note: note, startMinutes: time.start, endMinutes: time.end,
                                  weekdays: weekdays, effectiveStart: date, effectiveEnd: nil, createdAt: s.now, updatedAt: s.now)
            s.doc.rules.append(rule)
            s.summary = "Added routine “\(title)” \(clock(time.start))–\(clock(time.end)), \(weekdays.summary(startingAt: s.calendar.firstWeekday)), from \(date.isoString)"
            let first = s.occurrences(in: range).first { if case .recurring(rule.id, _) = $0.source { true } else { false } }
            var j: JSON = ["routine": s.json(rule)]
            if let first { j["first_block"] = s.json(first) }
            return j
        }
        let block = BlockRecord(id: UUID(), date: date, title: title, startMinutes: time.start, endMinutes: time.end,
                                category: category, note: note, createdAt: s.now, updatedAt: s.now)
        s.doc.blocks.append(block)
        s.summary = "Added block “\(title)” on \(date.isoString) \(clock(time.start))–\(clock(time.end))"
        let made = s.occurrences(in: date...date).first { $0.source == .single(blockID: block.id) }
        return ["block": made.map { s.json($0) } ?? [:]]
    }

    /// What a routine shows on `day`, with that day's own changes applied.
    private static func shown(_ rule: RuleRecord, on day: LocalDate?, _ s: Session) -> EventOccurrence {
        if let day, let o = s.doc.overrides.first(where: { $0.ruleID == rule.id && $0.originalDate == day }) {
            return RecurrenceEngine.apply(o.input, to: rule.input, originalDate: day)
        }
        return EventOccurrence(source: .recurring(ruleID: rule.id, originalDate: day ?? rule.effectiveStart), date: day ?? rule.effectiveStart,
                               title: rule.title, startMinutes: rule.startMinutes, endMinutes: rule.endMinutes,
                               category: rule.category, note: rule.note, isException: false)
    }

    private static func scope(_ a: Args, day: LocalDate?, allowing extra: [String] = []) throws -> String {
        let allowed = ["this", "all"] + extra
        guard let scope = try a.string("scope")?.lowercased() else {
            if day == nil { return "all" }
            throw ToolError("This block belongs to a routine. Say “scope”: \(allowed.joined(separator: ", ")).")
        }
        guard allowed.contains(scope) else { throw ToolError("“scope” must be one of: \(allowed.joined(separator: ", ")).") }
        if scope != "all", day == nil { throw ToolError("That id names the whole routine. Use the id of one day's block for scope “\(scope)”.") }
        return scope
    }

    static let updateBlock = Tool(
        "desk_update_block", "Change a time block", .edit,
        "Moves, resizes, renames or recolours a block. Only what you give changes. For a routine's block, say whether it is this day only or the whole routine.",
        blockProps.merging([
            "block_id": Prop.text("The block's id, from desk_get_days or desk_list_routines."),
            "date": Prop.text("Move it to this day (one block, or one day of a routine). " + Prop.day),
            "scope": Prop.choice(Prop.scope, ["this", "all"]),
            "repeat_on": Prop.list("For scope “all”: the weekdays the routine repeats on."),
        ]) { a, _ in a },
        required: ["block_id"]) { a, s in
        let title = try a.string("title")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = try a.minutes("start"), end = try a.minutes("end")
        let category = try a.category("category"), note = try a.string("note")
        let date = try a.date("date", s)
        func times(_ currentStart: Int, _ currentEnd: Int) throws -> (start: Int, end: Int) {
            // Moving the start alone keeps the length, as dragging a block does.
            let newStart = start ?? currentStart
            let newEnd = end ?? (start == nil ? currentEnd : newStart + (currentEnd - currentStart))
            guard newEnd > newStart else { throw ToolError("“end” must be after “start”.") }
            return TimeRules.normalized(start: newStart, end: newEnd)
        }

        switch try BlockRef(try a.require("block_id")) {
        case .single(let id):
            guard let i = s.doc.blocks.firstIndex(where: { $0.id == id }) else { throw ToolError("There is no block with that id.") }
            guard try a.weekdays("repeat_on") == nil else { throw ToolError("To make a block repeat, delete it and add it again with “repeat_on”.") }
            var block = s.doc.blocks[i]
            let time = try times(block.startMinutes, block.endMinutes)
            block.title = title ?? block.title
            block.date = date ?? block.date
            block.startMinutes = time.start
            block.endMinutes = time.end
            block.category = category ?? block.category
            block.note = note ?? block.note
            block.updatedAt = s.now
            s.doc.blocks[i] = block
            s.summary = "Changed block “\(block.title)”: now \(block.date.isoString) \(clock(block.startMinutes))–\(clock(block.endMinutes))"
            return ["block": s.occurrences(in: block.date...block.date).first { $0.source == .single(blockID: id) }.map { s.json($0) } ?? [:]]

        case .routine(let ruleID, let day):
            guard let r = s.doc.rules.firstIndex(where: { $0.id == ruleID }) else { throw ToolError("There is no routine with that id.") }
            var rule = s.doc.rules[r]
            let existing = day.flatMap { day in s.doc.overrides.firstIndex { $0.ruleID == ruleID && $0.originalDate == day } }
            let current = shown(rule, on: day, s)
            let time = try times(current.startMinutes, current.endMinutes)

            if try scope(a, day: day) == "this", let day {
                guard rule.input.generates(on: day, calendar: s.calendar) else { throw ToolError("That routine has no block on \(day.isoString).") }
                guard try a.weekdays("repeat_on") == nil else { throw ToolError("“repeat_on” changes the whole routine: use scope “all”.") }
                var o = existing.map { s.doc.overrides[$0] }
                    ?? OverrideRecord(id: UUID(), ruleID: ruleID, originalDate: day, isCancelled: false, updatedAt: s.now)
                let newTitle = title ?? current.title, newDate = date ?? current.date
                let newCategory = category ?? current.category, newNote = note ?? current.note
                o.isCancelled = false
                o.title = newTitle == rule.title ? nil : newTitle
                o.date = newDate == day ? nil : newDate
                o.startMinutes = time.start == rule.startMinutes ? nil : time.start
                o.endMinutes = time.end == rule.endMinutes ? nil : time.end
                o.category = newCategory == rule.category ? nil : newCategory
                o.note = newNote == rule.note ? nil : newNote
                o.updatedAt = s.now
                if let existing { s.doc.overrides.remove(at: existing) }
                if !o.isNoOp { s.doc.overrides.append(o) }
                s.summary = "Changed “\(newTitle)” for \(day.isoString) only: now \(newDate.isoString) \(clock(time.start))–\(clock(time.end))"
                let found = s.occurrences(in: min(day, newDate)...max(day, newDate)).first { $0.source == .recurring(ruleID: ruleID, originalDate: day) }
                return ["block": found.map { s.json($0) } ?? [:]]
            }

            guard date == nil else { throw ToolError("A whole routine has no single date. Change its days with “repeat_on”, or move one day with scope “this”.") }
            // What was asked for goes to the routine; the day it was asked through stops
            // overriding those same fields, so the change shows there too.
            var anchor = existing.map { s.doc.overrides[$0] }
            if let title { rule.title = title; anchor?.title = nil }
            if let category { rule.category = category; anchor?.category = nil }
            if let note { rule.note = note; anchor?.note = nil }
            if start != nil || end != nil {
                rule.startMinutes = time.start
                rule.endMinutes = time.end
                anchor?.startMinutes = nil
                anchor?.endMinutes = nil
            }
            if let weekdays = try a.weekdays("repeat_on") {
                guard !weekdays.isEmpty else { throw ToolError("A routine repeats on at least one day. Use desk_delete_block to remove it.") }
                rule.weekdays = weekdays
            }
            rule.updatedAt = s.now
            s.doc.rules[r] = rule
            if let existing, var anchor {
                anchor.updatedAt = s.now
                s.doc.overrides[existing] = anchor
            }
            // Days the routine no longer has, and changes that change nothing, are dropped.
            s.doc.overrides.removeAll { $0.ruleID == ruleID && (!rule.input.generates(on: $0.originalDate, calendar: s.calendar) || $0.isNoOp) }
            s.summary = "Changed routine “\(rule.title)”: \(clock(rule.startMinutes))–\(clock(rule.endMinutes)), \(rule.weekdays.summary(startingAt: s.calendar.firstWeekday))"
            return ["routine": s.json(rule)]
        }
    }

    static let deleteBlock = Tool(
        "desk_delete_block", "Delete a time block", .destructive,
        "Removes a block. For a routine: “this” skips that one day, “this_and_following” ends the routine the day before (earlier days keep it), “all” removes the routine from every day, past ones included.",
        ["block_id": Prop.text("The block's id, from desk_get_days or desk_list_routines."),
         "scope": Prop.choice("Needed for a routine's block. Ask the user which they mean when it is not clear.", ["this", "this_and_following", "all"])],
        required: ["block_id"]) { a, s in
        switch try BlockRef(try a.require("block_id")) {
        case .single(let id):
            guard let block = s.doc.blocks.first(where: { $0.id == id }) else { throw ToolError("There is no block with that id.") }
            s.doc.blocks.removeAll { $0.id == id }
            s.summary = "Deleted block “\(block.title)” on \(block.date.isoString) \(clock(block.startMinutes))–\(clock(block.endMinutes))"
            return ["deleted": s.summary]
        case .routine(let ruleID, let day):
            guard let r = s.doc.rules.firstIndex(where: { $0.id == ruleID }) else { throw ToolError("There is no routine with that id.") }
            let rule = s.doc.rules[r]
            @MainActor func removeRoutine() {
                s.doc.rules.remove(at: r)
                s.doc.overrides.removeAll { $0.ruleID == ruleID }
            }
            switch (try scope(a, day: day, allowing: ["this_and_following"]), day) {
            case ("this", let day?):
                guard rule.input.generates(on: day, calendar: s.calendar) else { throw ToolError("That routine has no block on \(day.isoString).") }
                if let i = s.doc.overrides.firstIndex(where: { $0.ruleID == ruleID && $0.originalDate == day }) {
                    s.doc.overrides[i].isCancelled = true
                    s.doc.overrides[i].updatedAt = s.now
                } else {
                    s.doc.overrides.append(OverrideRecord(id: UUID(), ruleID: ruleID, originalDate: day, isCancelled: true, updatedAt: s.now))
                }
                s.summary = "Skipped “\(rule.title)” on \(day.isoString)"
            case ("this_and_following", let day?):
                let last = s.calendar.adding(days: -1, to: day)
                if last < rule.effectiveStart {
                    removeRoutine()
                    s.summary = "Deleted routine “\(rule.title)” (it had not started before \(day.isoString))"
                } else {
                    s.doc.rules[r].effectiveEnd = last
                    s.doc.rules[r].updatedAt = s.now
                    s.doc.overrides.removeAll { $0.ruleID == ruleID && $0.originalDate > last }
                    s.summary = "Ended routine “\(rule.title)” after \(last.isoString)"
                }
            default:
                removeRoutine()
                s.summary = "Deleted routine “\(rule.title)” from every day"
            }
            return ["deleted": s.summary]
        }
    }

    // MARK: Projects and folders

    private static func folderID(_ a: Args, _ s: Session) throws -> UUID?? {
        guard let text = try a.string("folder_id")?.trimmingCharacters(in: .whitespaces) else { return nil }
        if text.isEmpty || text.lowercased() == "none" { return .some(nil) }
        return .some(try s.folder(a).id)
    }

    static let createProject = Tool(
        "desk_create_project", "Create a project", .edit,
        "Makes a project page: a title, notes and a task list, optionally inside a folder.",
        ["title": Prop.text("The project's title."), "notes": Prop.text("Notes to start with."),
         "tasks": Prop.list("Tasks to start with."), "folder_id": Prop.text("Put it in this folder (see desk_list_projects).")],
        required: ["title"]) { a, s in
        let folder = try folderID(a, s) ?? nil
        let tasks = (try a.strings("tasks") ?? []).map { TaskItem(text: $0.replacingOccurrences(of: "\n", with: " ")) }.trimmedForStorage
        let project = ProjectRecord(id: UUID(), folderID: folder, title: try a.require("title").trimmingCharacters(in: .whitespacesAndNewlines),
                                    notes: try a.string("notes") ?? "", tasks: tasks, sortOrder: s.nextProjectOrder(in: folder),
                                    createdAt: s.now, updatedAt: s.now)
        s.doc.projects.append(project)
        s.summary = "Created project “\(project.displayTitle)”"
        return s.projectJSON(project, full: true)
    }

    static let updateProject = Tool(
        "desk_update_project", "Change a project", .edit,
        "Renames a project, rewrites or adds to its notes, or moves it to a folder. “notes” replaces the text, so read the project first; “add_to_notes” only adds at the end. Its tasks are changed with the task tools.",
        ["project_id": Prop.text("The project's id."), "title": Prop.text("New title."),
         "notes": Prop.text("The whole notes. Replaces the text."), "add_to_notes": Prop.text("Text to add at the end of the notes."),
         "folder_id": Prop.text("Move it to this folder; “none” moves it out of any folder.")],
        required: ["project_id"]) { a, s in
        let project = try s.project(a)
        var did: [String] = []
        if let title = try a.string("title")?.trimmingCharacters(in: .whitespacesAndNewlines), title != project.title {
            s.editProject(project.id) { $0.title = title }
            did.append("renamed")
        }
        if let notes = try a.string("notes") {
            s.editProject(project.id) { $0.notes = notes }
            did.append("replaced notes")
        }
        if let more = try a.string("add_to_notes"), !more.isEmpty {
            s.editProject(project.id) { $0.notes = Session.appending(more, to: $0.notes) }
            did.append("added to notes")
        }
        if let folder = try folderID(a, s), folder != project.folderID {
            let order = s.nextProjectOrder(in: folder, except: project.id)
            s.editProject(project.id) { $0.folderID = folder; $0.sortOrder = order }
            did.append(folder == nil ? "moved out of its folder" : "moved to another folder")
        }
        guard !did.isEmpty else { throw ToolError("Nothing to change: give “title”, “notes”, “add_to_notes” or “folder_id”.") }
        let updated = try s.project(a)
        s.summary = "Project “\(updated.displayTitle)”: \(did.joined(separator: ", "))"
        return s.projectJSON(updated, full: true)
    }

    static let deleteProject = Tool(
        "desk_delete_project", "Delete a project", .destructive,
        "Deletes a project with its notes and tasks. Always confirm with the user first.",
        ["project_id": Prop.text("The project's id.")], required: ["project_id"]) { a, s in
        let project = try s.project(a)
        s.doc.projects.removeAll { $0.id == project.id }
        s.summary = "Deleted project “\(project.displayTitle)” (\(project.tasks.count) tasks)"
        return ["deleted": s.summary]
    }

    static let createFolder = Tool(
        "desk_create_folder", "Create a folder", .edit,
        "Makes a folder to keep projects in.", ["name": Prop.text("The folder's name.")], required: ["name"]) { a, s in
        let folder = FolderRecord(id: UUID(), name: try a.require("name").trimmingCharacters(in: .whitespacesAndNewlines),
                                  sortOrder: (s.doc.folders.map(\.sortOrder).max() ?? -1) + 1, createdAt: s.now, updatedAt: s.now)
        s.doc.folders.append(folder)
        s.summary = "Created folder “\(folder.name)”"
        return ["id": folder.id.uuidString, "name": folder.name]
    }

    static let renameFolder = Tool(
        "desk_rename_folder", "Rename a folder", .edit,
        "Gives a folder another name.", ["folder_id": Prop.text("The folder's id."), "name": Prop.text("The new name.")],
        required: ["folder_id", "name"]) { a, s in
        let folder = try s.folder(a)
        let name = try a.require("name").trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = s.doc.folders.firstIndex(where: { $0.id == folder.id }) {
            s.doc.folders[i].name = name
            s.doc.folders[i].updatedAt = s.now
        }
        s.summary = "Renamed folder “\(folder.name)” to “\(name)”"
        return ["id": folder.id.uuidString, "name": name]
    }

    static let deleteFolder = Tool(
        "desk_delete_folder", "Delete a folder", .destructive,
        "Removes a folder. Its projects are kept and move out of it.", ["folder_id": Prop.text("The folder's id.")],
        required: ["folder_id"]) { a, s in
        let folder = try s.folder(a)
        var order = s.nextProjectOrder(in: nil)
        for project in s.doc.projects where project.folderID == folder.id {
            let place = order
            s.editProject(project.id) { $0.folderID = nil; $0.sortOrder = place }
            order += 1
        }
        s.doc.folders.removeAll { $0.id == folder.id }
        s.summary = "Deleted folder “\(folder.name)” (its projects were kept)"
        return ["deleted": s.summary]
    }

    // MARK: Every day

    private static func habit(_ a: Args, _ s: Session) throws -> HabitRecord {
        let id = try a.requireUUID("habit_id")
        guard let habit = s.doc.habits.first(where: { $0.id == id }) else { throw ToolError("There is no Every day item with that id.") }
        return habit
    }

    static let addHabit = Tool(
        "desk_add_habit", "Add to the Every day list", .edit,
        "Adds something to the Every day checklist, shown on every day from today on.", ["text": Prop.text("The thing to do every day.")],
        required: ["text"]) { a, s in
        let habit = HabitRecord(text: try a.require("text").trimmingCharacters(in: .whitespacesAndNewlines),
                                sortOrder: (s.doc.habits.map(\.sortOrder).max() ?? -1) + 1, startsOn: s.today, createdAt: s.now)
        s.doc.habits.append(habit)
        s.summary = "Added “\(habit.text)” to the Every day list"
        return ["id": habit.id.uuidString, "text": habit.text]
    }

    static let renameHabit = Tool(
        "desk_rename_habit", "Reword an Every day item", .edit,
        "Changes the wording of an Every day item. Days that already checked it off keep the old wording.",
        ["habit_id": Prop.text("The item's id."), "text": Prop.text("The new wording.")], required: ["habit_id", "text"]) { a, s in
        let habit = try habit(a, s)
        let text = try a.require("text").trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = s.doc.habits.firstIndex(where: { $0.id == habit.id }) {
            s.doc.habits[i].text = text
            s.doc.habits[i].updatedAt = s.now
        }
        s.summary = "Reworded Every day item “\(habit.text)” to “\(text)”"
        return ["id": habit.id.uuidString, "text": text]
    }

    static let removeHabit = Tool(
        "desk_remove_habit", "Remove from the Every day list", .destructive,
        "Takes an item off the Every day checklist from today on. Earlier days keep it.",
        ["habit_id": Prop.text("The item's id.")], required: ["habit_id"]) { a, s in
        let habit = try habit(a, s)
        if habit.startsOn >= s.today {
            s.doc.habits.removeAll { $0.id == habit.id }
        } else if let i = s.doc.habits.firstIndex(where: { $0.id == habit.id }) {
            s.doc.habits[i].endsAfter = s.calendar.adding(days: -1, to: s.today)
            s.doc.habits[i].updatedAt = s.now
        }
        s.summary = "Removed “\(habit.text)” from the Every day list"
        return ["removed": habit.text]
    }

    static let checkHabit = Tool(
        "desk_check_habit", "Check off an Every day item", .edit,
        "Checks an Every day item off for a day, or unchecks it.",
        ["habit_id": Prop.text("The item's id, from the day's every_day list."), "date": Prop.text(Prop.day + " Defaults to today."),
         "done": Prop.flag("true checks it off (the default), false unchecks it.")], required: ["habit_id"]) { a, s in
        let id = try a.requireUUID("habit_id")
        let date = try a.date("date", s) ?? s.today
        let done = try a.bool("done") ?? true
        let checks = s.doc.pages.first { $0.date == date }?.habits ?? []
        if checks.contains(where: { $0.id == id }) != done {
            let after = DailyChecklist.toggling(id, on: date, habits: s.doc.habits, checks: checks, now: s.now)
            guard after != checks else { throw ToolError("That item is not on the Every day list on \(date.isoString).") }
            s.editPage(date) { $0.habits = after }
        }
        let text = s.everyDay(on: date).first { $0["id"] as? String == id.uuidString }?["text"] as? String ?? "?"
        s.summary = "\(done ? "Checked off" : "Unchecked") “\(text)” on \(date.isoString)"
        return ["date": date.isoString, "every_day": s.everyDay(on: date)]
    }

    // MARK: Undo

    static let undoEdit = Tool(
        "desk_undo_edit", "Undo one of the AI's edits", .edit,
        "Takes back one edit made through this tool (see desk_edit_log). Anything that edit touched and that was changed again since is left as it is now.",
        ["edit_id": Prop.text("The edit's id, from desk_edit_log or from the edit's own result.")], required: ["edit_id"]) { a, s in
        let id = try a.require("edit_id").trimmingCharacters(in: .whitespaces)
        let entries = EditLog.read(s.paths.logURL)
        guard let entry = entries.first(where: { $0.id == id }) else { throw ToolError("There is no edit with that id. See desk_edit_log.") }
        guard !entries.contains(where: { $0.undoes == id }) else { throw ToolError("That edit was already undone.") }
        var values = s.replica.values
        var restored = 0, changedSince = 0
        for change in entry.changes {
            if values[change.key] == change.after?.value {
                values[change.key] = change.before?.value
                restored += 1
            } else {
                changedSince += 1
            }
        }
        guard restored > 0 else { throw ToolError("Everything that edit touched has been changed again since, so there is nothing left to undo.") }
        s.doc = BackupDocument.assembling(values: values, stamps: s.replica.stamps, exportedAt: s.now, timeZone: s.calendar.timeZone.identifier)
        s.undoing = id
        s.summary = "Undid: \(entry.summary)"
        var j: JSON = ["undone": entry.summary]
        if changedSince > 0 { j["note"] = "\(changedSince) part\(changedSince == 1 ? "" : "s") of that edit had been changed again since and were left as they are." }
        return j
    }
}
