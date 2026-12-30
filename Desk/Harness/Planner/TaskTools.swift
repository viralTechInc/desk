import Foundation

/// Tools over the To-dos board: every task list in Desk (days, weeks, projects), through the
/// same `PlannerStore` the apps edit, so a change shows at once and syncs.
enum TaskTools {
    static let addName = "todos_add"
    static let listName = "todos_list"
    static let updateName = "todos_update"
    private static let longestList = 200

    /// The details `todos_add` and `todos_update` share.
    private static let details: [ToolSchema.Property] = [
        .oneOf("column", TaskStage.allCases.map(\.rawValue), "Where it stands on the board. todo when unsure; followup to get back to someone; waiting when it depends on someone else."),
        .string("due", "The day it must be finished, as YYYY-MM-DD. Only when there is a real deadline."),
        .oneOf("flag", TaskFlag.allCases.map(\.rawValue), "How much it matters. Leave out unless the person says or it is clear."),
        .string("plan_day", "The day they mean to do it, as YYYY-MM-DD. It then shows on that Day page."),
        .string("plan_week", "Any day of the week they mean to do it in, as YYYY-MM-DD, when no exact day is known."),
    ]

    /// Adding one to-do. It answers only with what it was given, never with what else is in
    /// Desk, so it can be offered where the model sees nothing. `canLook` is false there, and a
    /// project or source it can't match is said in general words.
    static func add(_ store: PlannerStore, mail: (any MailReading)? = nil, canLook: Bool) -> FunctionTool {
        var fields: [ToolSchema.Property] = [
            .string("text", "The to-do, short and starting with a verb, in the person's language.", required: true),
            .string("project", "The project it belongs to: its exact title\(canLook ? " or id" : ", when the person names one"). Without one it goes on a day's or week's own list (today's when no plan is given)."),
        ] + details + [.string("notes", "Details worth keeping with it: context, names, links.")]
        if canLook {
            fields += [.string("mail_id", "The id of the email it comes from, so it links back to it."),
                       .string("meeting_id", "The id of the meeting it comes from, so it links back to it.")]
        }
        return FunctionTool(name: addName,
                            description: "Add one to-do to Desk's To-dos board. Call it once per to-do.",
                            effect: .write, schema: ToolSchema.object(fields)) { args in
            let text = try oneLine(args.require("text"))
            let projectKey = args.string("project")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return try await MainActor.run { () throws -> ToolOutput in
                let today = store.calendar.today(now: store.now())
                var task = TaskItem(text: text)
                try apply(args, to: &task, calendar: store.calendar)
                let plan = try plan(args, calendar: store.calendar) ?? nil
                if canLook {
                    if let id = args.string("mail_id"), !id.isEmpty {
                        guard let item = mail?.mail(id: id) else { throw ToolFailure("There is no email with the id “\(id)”. Use an id from mail_list or mail_search.") }
                        task.mail = item.link
                    }
                    if let id = args.string("meeting_id"), !id.isEmpty {
                        guard let m = store.meetingRecords().first(where: { $0.id.uuidString == id.uppercased() }) else {
                            throw ToolFailure("There is no meeting with the id “\(id)”. Use an id from meetings_list.")
                        }
                        task.meeting = TaskMeetingLink(id: m.id, title: m.title)
                    }
                }
                let source: TaskSource
                if !projectKey.isEmpty {
                    do { source = .project(try ProjectTools.project(projectKey, in: store).id) } catch {
                        if canLook { throw error }
                        throw ToolFailure("That project can't be used. Ask the person for its exact title, or leave the project out.")
                    }
                    task.plan = plan
                } else {
                    source = switch plan {
                    case .day(let day): .day(day)
                    case .week(let day): .week(store.calendar.startOfWeek(containing: day))
                    case nil: .day(today)
                    }
                }
                let stage = task.stage
                guard store.addTask(task, to: source) else { throw ToolFailure("The to-do could not be added.") }
                if stage == .done { store.updateTask(task.id, in: source) { $0.doneOn = today.key; $0.doneAt = store.now() } }
                let place = switch source {
                case .project: "the project “\(projectKey)”" + (plan.map { ", planned for \(said($0, store.calendar))" } ?? "")
                case .day(let day): said(.day(day), store.calendar)
                case .week(let day): said(.week(day), store.calendar)
                }
                return ToolOutput("Added “\(text)” to \(place) (\(stage.label), id \(task.id.uuidString)).")
            }
        }
    }

    static func list(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: listName,
                     description: "List the person's to-dos from every project, today, this week and the days ahead, with their column, due day, flag, plan and notes. Finished ones are left out unless asked for.",
                     effect: .read,
                     schema: ToolSchema.object([
                        .string("project", "Only this project (id or exact title)."),
                        .oneOf("column", TaskStage.allCases.map(\.rawValue), "Only this column (done for finished ones)."),
                        .oneOf("dates", BoardDates.allCases.map(\.rawValue), "Only to-dos due or planned then; today and thisWeek include late ones."),
                        .string("search", "Only to-dos with these words."),
                     ])) { args in
            let search = args.string("search") ?? ""
            let key = args.string("project") ?? ""
            let column = try choice(args.string("column"), "column", TaskStage.self)
            let dates = try choice(args.string("dates"), "dates", BoardDates.self) ?? .all
            return try await MainActor.run { () throws -> ToolOutput in
                let today = store.calendar.today(now: store.now())
                let scope: BoardScope = key.isEmpty ? .everything : .project(try ProjectTools.project(key, in: store).id)
                let board = TaskBoard(lists: store.boardLists(today: today), scope: scope, dates: dates, search: search,
                                      today: today, calendar: store.calendar)
                let stages = column.map { [$0] } ?? TaskStage.allCases.filter { $0 != .done }
                let cards = stages.flatMap(board.cards(in:))
                var out: [String: JSONValue] = ["todos": .array(cards.prefix(longestList).map { json($0, store.calendar) })]
                if cards.count > longestList { out["not_shown"] = .number(Double(cards.count - longestList)) }
                return .json(.object(out))
            }
        }
    }

    static func update(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: updateName,
                     description: "Change one to-do found with todos_list: its words, column (done finishes it), due day, flag, notes, plan or project. Only what you give changes; give an empty string to clear due, flag, notes, plan_day or plan_week.",
                     effect: .write,
                     schema: ToolSchema.object([
                        .string("id", "The to-do's id.", required: true),
                        .string("text", "New wording."),
                        .string("project", "Move it to this project (id or exact title)."),
                     ] + details + [
                        .string("add_notes", "Text to add under its notes."),
                        .string("notes", "Replaces all its notes; prefer add_notes."),
                     ])) { args in
            let idText = try args.require("id")
            return try await MainActor.run { () throws -> ToolOutput in
                let today = store.calendar.today(now: store.now())
                guard let id = UUID(uuidString: idText),
                      let list = store.boardLists(today: today).first(where: { $0.tasks.contains { $0.id == id } }),
                      var task = list.tasks.first(where: { $0.id == id }) else {
                    throw ToolFailure("There is no to-do with that id. It may have moved or been deleted; use todos_list again.")
                }
                // Everything is checked before anything is written.
                if let text = args.string("text") { task.text = try oneLine(text) }
                try apply(args, to: &task, calendar: store.calendar, on: today, now: store.now())
                if let more = args.string("add_notes"), !more.isEmpty {
                    task.notes = [task.notes, more].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                }
                let plan = try plan(args, calendar: store.calendar)
                var target: TaskSource?
                if let key = args.string("project"), !key.isEmpty { target = .project(try ProjectTools.project(key, in: store).id) }

                var source = list.source
                store.updateTask(id, in: source) { $0 = task }
                if let target, target != source {
                    store.moveTask(id, from: source, to: target)
                    source = target
                }
                if let plan { source = store.planTask(id, in: source, for: plan) }
                guard let card = store.boardLists(today: today).first(where: { $0.source == source }).flatMap({ list in
                    list.tasks.first { $0.id == id }.map { BoardCard(task: $0, source: source, listTitle: list.title) }
                }) else { return ToolOutput("Changed “\(task.text)”.") }
                return ToolOutput("Changed: \(json(card, store.calendar).jsonString())")
            }
        }
    }

    // MARK: Pieces

    static func json(_ card: BoardCard, _ calendar: DeskCalendar) -> JSONValue {
        let t = card.task
        var out: [String: JSONValue] = ["id": .string(t.id.uuidString), "text": .string(t.text), "column": .string(t.stage.rawValue)]
        switch card.source {
        case .project: out["project"] = .string(card.listTitle)
        case .day(let day): out["on_day"] = .string(day.isoString)
        case .week(let day): out["in_week_of"] = .string(day.isoString)
        }
        if case .project = card.source, let plan = t.plan {
            switch plan {
            case .day(let day): out["plan_day"] = .string(day.isoString)
            case .week(let day): out["plan_week"] = .string(calendar.startOfWeek(containing: day).isoString)
            }
        }
        if let due = t.dueDate { out["due"] = .string(due.isoString) }
        if let flag = t.priority { out["flag"] = .string(flag.rawValue) }
        if let notes = t.notes, !notes.isEmpty { out["notes"] = .string(String(notes.prefix(1_000))) }
        if let mail = t.mail { out["from_email"] = .string(mail.subject) }
        if let meeting = t.meeting { out["from_meeting"] = .string(meeting.title) }
        return .object(out)
    }

    /// Sets the given details; an empty string clears one.
    private static func apply(_ args: ToolArguments, to task: inout TaskItem, calendar: DeskCalendar,
                              on day: LocalDate? = nil, now: Date = Date()) throws {
        if let due = args.string("due") {
            task.dueDate = due.isEmpty ? nil : try CalendarTools.date(due, "due", calendar)
        }
        if let flag = args.string("flag") { task.priority = try choice(flag, "flag", TaskFlag.self) }
        if let notes = args.string("notes") { task.notes = notes.isEmpty ? nil : notes }
        if let stage = try choice(args.string("column"), "column", TaskStage.self) {
            var one = [task]
            one.setStage(stage, id: task.id, on: day, now: now)
            task = one[0]
        }
    }

    /// The plan given: `.some(nil)` clears it, nil leaves it alone.
    private static func plan(_ args: ToolArguments, calendar: DeskCalendar) throws -> TaskPlan?? {
        if let day = args.string("plan_day"), !day.isEmpty { return .some(.day(try CalendarTools.date(day, "plan_day", calendar))) }
        if let week = args.string("plan_week"), !week.isEmpty { return .some(.week(try CalendarTools.date(week, "plan_week", calendar))) }
        return args.string("plan_day") != nil || args.string("plan_week") != nil ? .some(nil) : nil
    }

    private static func choice<T: RawRepresentable & CaseIterable>(_ text: String?, _ key: String, _ type: T.Type) throws -> T? where T.RawValue == String {
        guard let text, !text.isEmpty else { return nil }
        guard let found = T.allCases.first(where: { $0.rawValue.lowercased() == text.lowercased() }) else {
            throw ToolFailure("“\(key)” must be one of: \(T.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return found
    }

    private static func oneLine(_ text: String) throws -> String {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !line.isEmpty else { throw ToolFailure("“text” can't be blank.") }
        return line
    }

    private static func said(_ plan: TaskPlan, _ calendar: DeskCalendar) -> String {
        switch plan {
        case .day(let day): "\(calendar.weekday(of: day).fullName) \(day.isoString)"
        case .week(let day): "the week of \(calendar.startOfWeek(containing: day).isoString)"
        }
    }
}
