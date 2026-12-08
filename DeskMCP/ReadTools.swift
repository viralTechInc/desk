import Foundation

// The tools that only look.

@MainActor
enum ReadTools {
    static let all: [Tool] = [overview, getDays, listDays, getWeek, listProjects, getProject, listRoutines, openTasks, search, editLog]

    static let overview = Tool(
        "desk_overview", "Planner overview", .read,
        "Start here. Says what today is, how far back the planner goes, which devices sync, and lists the projects, folders, routines count and the Every day checklist.") { _, s in
        var j: JSON = [
            "today": s.today.isoString, "weekday": s.calendar.weekday(of: s.today).fullName,
            "time_zone": s.calendar.timeZone.identifier,
            "week_starts_on": s.calendar.firstWeekday.fullName,
            "devices": s.peers.map { ["name": $0.deviceName, "last_wrote": s.stamp($0.updatedAt)] as JSON },
            "counts": [
                "daily_pages": s.doc.pages.count, "weeks": s.doc.weeks.count, "blocks": s.doc.blocks.count,
                "routines": s.doc.rules.count, "projects": s.doc.projects.count, "folders": s.doc.folders.count,
            ] as JSON,
            "can_edit": !Server.readOnly,
        ]
        let days = s.doc.pages.map(\.date) + s.doc.blocks.map(\.date) + s.doc.rules.map(\.effectiveStart)
        if let first = days.min() { j["history_starts"] = first.isoString }
        if let last = (s.doc.pages.map(\.date) + s.doc.blocks.map(\.date)).max() { j["latest_day_with_content"] = last.isoString }
        j["folders"] = s.doc.folders.map { ["id": $0.id.uuidString, "name": $0.name] as JSON }
        j["projects"] = s.doc.projects.map { s.projectJSON($0, full: false) }
        j["every_day"] = s.doc.habits.filter { $0.isOnList(from: s.today) }.map { ["id": $0.id.uuidString, "text": $0.text] as JSON }
        j["not_included"] = "Calendar events, mail and meeting transcripts are not part of the synced planner."
        return j
    }

    static let getDays = Tool(
        "desk_get_days", "Read days", .read,
        "One day or a run of days in full: top priorities, brain dump, tasks, the Every day checklist and the time blocks (routines included). At most 31 days per call; use desk_list_days to find which days have notes.",
        ["from": Prop.text(Prop.day + " Defaults to today."), "to": Prop.text("Last day, inclusive. Defaults to “from”."),
         "blocks": Prop.flag("Include the time blocks. Defaults to true.")]) { a, s in
        let from = try a.date("from", s) ?? s.today
        let to = try a.date("to", s) ?? from
        guard from <= to else { throw ToolError("“from” must not be after “to”.") }
        guard s.calendar.days(from: from, to: to) < 31 else { throw ToolError("At most 31 days per call. Ask for a shorter range.") }
        let blocks = try a.bool("blocks") ?? true ? s.occurrences(in: from...to) : nil
        return ["days": s.calendar.days(in: from...to).map { s.dayJSON($0, blocks: blocks) }]
    }

    static let listDays = Tool(
        "desk_list_days", "List days with notes", .read,
        "An index of the days that have anything written on them (priorities, brain dump, tasks, checked habits), newest first, with the priorities and counts. Use it to browse history, then desk_get_days for the full pages.",
        ["from": Prop.text(Prop.day + " Defaults to the start of the planner."), "to": Prop.text("Last day, inclusive. Defaults to the latest day."),
         "limit": Prop.number("How many days at most. Defaults to 120.")]) { a, s in
        let from = try a.date("from", s), to = try a.date("to", s)
        let limit = max(1, try a.int("limit") ?? 120)
        let pages = s.doc.pages.filter { page in (from.map { page.date >= $0 } ?? true) && (to.map { page.date <= $0 } ?? true) }
            .sorted { $0.date > $1.date }
        var j: JSON = ["days": pages.prefix(limit).map { page -> JSON in
            var d: JSON = ["date": page.date.isoString, "weekday": s.calendar.weekday(of: page.date).shortName]
            let priorities = page.priorities.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if !priorities.isEmpty { d["priorities"] = priorities }
            if !page.tasks.isEmpty {
                d["tasks_done"] = page.tasks.doneCount
                d["tasks_open"] = page.tasks.count - page.tasks.doneCount
            }
            if !page.brainDump.isEmpty { d["brain_dump_length"] = page.brainDump.count }
            if !page.habits.isEmpty { d["every_day_checked"] = page.habits.count }
            return d
        }]
        if pages.count > limit { j["more"] = "\(pages.count - limit) earlier days not shown. Call again with “to” set before \(pages[limit - 1].date.isoString)." }
        return j
    }

    static let getWeek = Tool(
        "desk_get_week", "Read a week", .read,
        "A week's own page: intentions, brain dump, tasks and the weekly review, if one was written. For the week's days and blocks use desk_get_days.",
        ["date": Prop.text("Any day of the week. " + Prop.day + " Defaults to today.")]) { a, s in
        s.weekJSON(s.calendar.startOfWeek(containing: try a.date("date", s) ?? s.today))
    }

    static let listProjects = Tool(
        "desk_list_projects", "List projects", .read,
        "Every project with its folder and how many tasks are open and done.") { _, s in
        ["folders": s.doc.folders.map { ["id": $0.id.uuidString, "name": $0.name] as JSON },
         "projects": s.doc.projects.map { s.projectJSON($0, full: false) }]
    }

    static let getProject = Tool(
        "desk_get_project", "Read a project", .read,
        "A project in full: title, notes and tasks.",
        ["project_id": Prop.text("The project's id, from desk_list_projects.")], required: ["project_id"]) { a, s in
        let id = try a.requireUUID("project_id")
        guard let project = s.doc.projects.first(where: { $0.id == id }) else { throw ToolError("There is no project with that id.") }
        return s.projectJSON(project, full: true)
    }

    static let listRoutines = Tool(
        "desk_list_routines", "List routines", .read,
        "The weekly routines: blocks that repeat on chosen weekdays.") { _, s in
        ["routines": s.doc.rules.map { s.json($0) }]
    }

    static let openTasks = Tool(
        "desk_open_tasks", "List unfinished tasks", .read,
        "Every task not done yet, from the daily pages, the week pages and the projects, with where each one lives.") { _, s in
        var found: [JSON] = []
        func add(_ tasks: [TaskItem], _ place: String) {
            for task in tasks where !task.isDone && !task.isBlankText { found.append(["id": task.id.uuidString, "text": task.text, "in": place]) }
        }
        for page in s.doc.pages.reversed() { add(page.tasks, "day \(page.date.isoString)") }
        for week in s.doc.weeks.reversed() { add(week.tasks, "week of \(week.weekStart.isoString)") }
        for project in s.doc.projects { add(project.tasks, "project “\(project.displayTitle)”") }
        return ["open_tasks": found]
    }

    static let search = Tool(
        "desk_search", "Search the planner", .read,
        "Finds text anywhere in the planner, across all of its history: priorities, brain dumps, tasks, week pages and reviews, blocks, routines, projects and the Every day list. Every word must appear; case and accents are ignored. Newest first.",
        ["query": Prop.text("The words to look for."),
         "from": Prop.text("Only days on or after this. " + Prop.day), "to": Prop.text("Only days on or before this."),
         "limit": Prop.number("How many results at most. Defaults to 50.")], required: ["query"]) { a, s in
        let words = folded(try a.require("query")).split(whereSeparator: \.isWhitespace).map(String.init)
        let from = try a.date("from", s), to = try a.date("to", s)
        let limit = max(1, try a.int("limit") ?? 50)
        var hits: [(day: Int, hit: JSON)] = []
        func inRange(_ day: LocalDate) -> Bool { (from.map { day >= $0 } ?? true) && (to.map { day <= $0 } ?? true) }
        func matches(_ text: String) -> Bool {
            let t = folded(text)
            return words.allSatisfy { t.contains($0) }
        }
        func add(_ text: String, kind: String, place: String, day: Int, extra: JSON = [:]) {
            guard matches(text) else { return }
            var hit: JSON = ["kind": kind, "in": place, "text": text.count > 400 ? String(text.prefix(400)) + "…" : text]
            hit.merge(extra) { a, _ in a }
            hits.append((day, hit))
        }
        /// Free text is searched a line at a time, so the result is the line that matched.
        func addLines(_ text: String, kind: String, place: String, day: Int, extra: JSON = [:]) {
            for line in text.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                add(line, kind: kind, place: place, day: day, extra: extra)
            }
        }
        func addTasks(_ tasks: [TaskItem], place: String, day: Int) {
            for task in tasks { add(task.text, kind: task.isDone ? "task (done)" : "task", place: place, day: day, extra: ["id": task.id.uuidString]) }
        }
        let undated = from == nil && to == nil
        for page in s.doc.pages where inRange(page.date) {
            let place = "day \(page.date.isoString)"
            for line in page.priorities { add(line, kind: "priority", place: place, day: page.date.key) }
            addLines(page.brainDump, kind: "brain dump", place: place, day: page.date.key)
            addTasks(page.tasks, place: place, day: page.date.key)
            for check in page.habits { add(check.text, kind: "every day (done)", place: place, day: page.date.key) }
        }
        for week in s.doc.weeks where inRange(week.weekStart) || inRange(s.calendar.adding(days: 6, to: week.weekStart)) {
            let place = "week of \(week.weekStart.isoString)"
            for line in week.intentions { add(line, kind: "intention", place: place, day: week.weekStart.key) }
            addLines(week.brainDump, kind: "week brain dump", place: place, day: week.weekStart.key)
            addTasks(week.tasks, place: place, day: week.weekStart.key)
            for question in WeekReview.allQuestions {
                addLines(week.review?.answer(question.id) ?? "", kind: "review: \(question.prompt)", place: place, day: week.weekStart.key)
            }
        }
        for block in s.doc.blocks where inRange(block.date) {
            add(block.title + (block.note.isEmpty ? "" : " — " + block.note), kind: "block", place: "day \(block.date.isoString) \(clock(block.startMinutes))–\(clock(block.endMinutes))",
                day: block.date.key, extra: ["id": "single:\(block.id.uuidString)"])
        }
        if undated {
            for rule in s.doc.rules {
                add(rule.title + (rule.note.isEmpty ? "" : " — " + rule.note), kind: "routine", place: rule.weekdays.summary(startingAt: s.calendar.firstWeekday),
                    day: Int.max - 2, extra: ["id": "rule:\(rule.id.uuidString)"])
            }
            for project in s.doc.projects {
                let place = "project “\(project.displayTitle)”"
                add(project.title, kind: "project", place: place, day: Int.max - 1, extra: ["id": project.id.uuidString])
                addLines(project.notes, kind: "project notes", place: place, day: Int.max - 1, extra: ["project_id": project.id.uuidString])
                addTasks(project.tasks, place: place, day: Int.max - 1)
            }
            for habit in s.doc.habits { add(habit.text, kind: "every day", place: "Every day list", day: Int.max - 3, extra: ["id": habit.id.uuidString]) }
        }
        let sorted = hits.sorted { $0.day > $1.day }
        var j: JSON = ["results": sorted.prefix(limit).map(\.hit), "found": sorted.count]
        if sorted.count > limit { j["more"] = "Only the first \(limit) are shown. Narrow the dates or raise “limit”." }
        return j
    }

    static let editLog = Tool(
        "desk_edit_log", "List the AI's edits", .read,
        "The edits made through this tool, newest first, each with the id desk_undo_edit takes. Edits made in the Desk apps are not listed.",
        ["limit": Prop.number("How many at most. Defaults to 20.")]) { a, s in
        let entries = EditLog.read(s.paths.logURL)
        let undone = Set(entries.compactMap(\.undoes))
        let limit = max(1, try a.int("limit") ?? 20)
        return ["edits": entries.reversed().prefix(limit).map { entry -> JSON in
            var j: JSON = ["id": entry.id, "at": s.stamp(entry.at), "tool": entry.tool, "what": entry.summary]
            if undone.contains(entry.id) { j["undone"] = true }
            if let target = entry.undoes { j["undoes"] = target }
            return j
        }, "total": entries.count]
    }
}
