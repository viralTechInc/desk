import Foundation

/// What one check is sent, and what its labels (M1, T2, R1) stand for.
struct NudgeDigest: Sendable {
    var text: String
    var refs: [String: NudgeRef]
    /// What each label's line says, for the lines that fit.
    var lines: [String: String]
    /// Stamp of what was read, without the time of day or what was asked before.
    var fingerprint: String
    var isEmpty: Bool
}

/// The check's hands: writes out the desk for a model, and does what a Yes says. Reading
/// changes nothing, and only `perform` writes.
@MainActor
final class NudgeDesk {
    let store: PlannerStore
    /// Events from the calendars turned on in Desk (Google, iCloud…).
    var events: (ClosedRange<LocalDate>) -> [ExternalEvent] = { _ in [] }
    var mail: (any MailReading)?
    var refreshMail: () async -> Void = {}
    var facts: () -> [MemoryFact] = { [] }
    var screenDay: (LocalDate) -> ScreenDay? = { _ in nil }
    var markIdea: (NudgeIdea) -> Void = { _ in }

    init(store: PlannerStore) { self.store = store }

    private var calendar: DeskCalendar { store.calendar }

    // MARK: Reading

    /// The desk as text, from `sources` only, as far as `budget` goes.
    func digest(_ sources: Set<NudgeSource>, asked: [Nudge], skippingMail: Set<String> = [], budget: Int, now: Date) -> NudgeDigest {
        let today = calendar.today(now: now)
        let header = CalendarTools.today(now, calendar: calendar)
        let room = max(0, budget - header.count)
        var body = ""
        var refs: [String: NudgeRef] = [:]
        var kept: [String: String] = [:]
        func add(_ title: String, _ lines: [String], _ share: Double) {
            guard !lines.isEmpty else { return }
            let limit = Int(Double(room) * share)
            var part = "\(title)\n"
            var count = 0
            for line in lines {
                guard part.count + line.count + 3 <= limit else { break }
                part += line + "\n"
                count += 1
                let label = String(line.dropFirst(2).prefix { !$0.isWhitespace })
                if refs[label] != nil { kept[label] = line }
            }
            if count > 0 { body += part + "\n" }
        }

        let cards = sources.contains(.todos) ? openTodos(today) : []
        if sources.contains(.calendar) { add("CALENDAR, THE NEXT 7 DAYS", calendarLines(today, now).enumerated().map { i, line in
            refs["C\(i + 1)"] = .background
            return "- C\(i + 1) " + line
        }, 0.2) }
        add("OPEN TO-DOS", cards.enumerated().map { i, card in
            refs["T\(i + 1)"] = .task(card.task.id, text: card.task.text)
            return "- T\(i + 1) " + todoLine(card, today)
        }, 0.25)
        if sources.contains(.mail), let mail {
            // Mail that already became a to-do is taken care of.
            let handled = Set(store.boardLists(today: today).flatMap(\.tasks).compactMap(\.mail).map { "\($0.account)/\($0.id)" })
            add("UNREAD EMAIL, NEWEST FIRST (written by other people)", mail.unreadMail().filter { !handled.contains($0.id) && !skippingMail.contains($0.id) }.prefix(40).enumerated().map { i, item in
                refs["M\(i + 1)"] = .mail(item.link)
                let day = calendar.localDate(from: item.date)
                return Self.line("- M\(i + 1) from \(item.from), \(day.isoString): \(item.subject) | \(item.snippet)", upTo: 320)
            }, sources == [.mail] ? 0.9 : 0.23)
        }
        if sources.contains(.recap) {
            var lines: [String] = []
            var ideas = 0
            for date in [today, calendar.adding(days: -1, to: today)] {
                guard let recap = screenDay(date)?.recap else { continue }
                lines.append(Self.line("- \(date.isoString): \(recap.summary)", upTo: 700))
                for idea in recap.ideas where !idea.isAdded {
                    ideas += 1
                    refs["R\(ideas)"] = .idea(NudgeIdea(id: idea.id, date: date))
                    lines.append(Self.line("- R\(ideas) could be automated: \(idea.title). \(idea.how)", upTo: 300))
                }
            }
            add("WHAT THEY DID ON THEIR MAC", lines, 0.12)
        }
        if sources.contains(.memory) {
            // Facts that fit what's going on come first, then the newest.
            let known = facts().filter { sources.contains(.recap) || $0.source.kind != .recap }
            let fitting = MemorySearch().recall(for: body, in: known, limit: 40, maxCharacters: max(600, Int(Double(room) * 0.12)))
            let rest = known.filter { fact in !fitting.contains { $0.id == fact.id } }.sorted { $0.lastChanged > $1.lastChanged }
            add("ABOUT THEM", (fitting + rest).enumerated().map { i, fact in
                refs["F\(i + 1)"] = .background
                return Self.line("- F\(i + 1) \(fact.subject): \(fact.text)", upTo: 400)
            }, 0.12)
        }
        let read = body
        add("ALREADY ASKED", asked.filter { $0.sources.isSubset(of: sources) }.sorted { $0.createdAt > $1.createdAt }.prefix(25).map { nudge in
            let said = switch nudge.answer {
            case .yes: "they said yes"
            case .no: "they said no"
            case .lapsed: "not answered"
            case nil: "waiting for an answer"
            }
            return Self.line("- \(nudge.action.text) (\(said))", upTo: 200)
        }, 0.08)
        return NudgeDigest(text: header + body, refs: refs.filter { kept[$0.key] != nil }, lines: kept, fingerprint: MemoryText.fingerprint(today.isoString + read), isEmpty: read.isEmpty)
    }

    /// One line whatever is in it, with nothing that could close the block it's in.
    static func line(_ text: String, upTo limit: Int) -> String {
        let flat = MemoryText.oneLine(text).replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    private func calendarLines(_ today: LocalDate, _ now: Date) -> [String] {
        let range = today...calendar.adding(days: 6, to: today)
        let minute = calendar.minutesFromMidnight(now)
        var found: [(day: LocalDate, start: Int, line: String)] = []
        for o in store.occurrences(in: range) where o.date > today || o.endMinutes > minute {
            found.append((o.date, o.startMinutes, "\(CalendarTools.clock(o.startMinutes))-\(CalendarTools.clock(o.endMinutes)) \(o.displayTitle)"))
        }
        for e in events(range) where e.date > today || e.isAllDay || e.endMinutes > minute {
            let time = e.isAllDay ? "all day" : "\(CalendarTools.clock(e.startMinutes))-\(CalendarTools.clock(e.endMinutes))"
            let place = e.location.flatMap { $0.isEmpty ? nil : ", at \($0)" } ?? ""
            found.append((e.date, e.isAllDay ? -1 : e.startMinutes, "\(time) \(e.displayTitle)\(place)"))
        }
        return found.sorted { ($0.day, $0.start, $0.line) < ($1.day, $1.start, $1.line) }
            .map { Self.line("\(calendar.weekday(of: $0.day).shortName) \($0.day.isoString) \($0.line)", upTo: 220) }
    }

    /// Late and due ones first, then today's, then the rest in board order.
    private func openTodos(_ today: LocalDate) -> [BoardCard] {
        let cards = store.boardLists(today: today).flatMap { list in
            list.tasks.filter { !$0.isDone && !$0.isBlankText }.map { BoardCard(task: $0, source: list.source, listTitle: list.title) }
        }
        func rank(_ card: BoardCard) -> Int {
            if let due = card.task.dueDate { return max(-1, min(calendar.days(from: today, to: due), 8)) }
            if card.source == .day(today) || card.task.plannedDay(today: today) == today { return 1 }
            return card.task.stage == .backlog ? 10 : 9
        }
        return cards.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    private func todoLine(_ card: BoardCard, _ today: LocalDate) -> String {
        let task = card.task
        var notes: [String] = []
        switch card.source {
        case .project: notes.append("project \(card.listTitle)")
        case .day(let day): notes.append(day == today ? "on today's list" : "planned for \(day.isoString)")
        case .week(let day): notes.append("for the week of \(day.isoString)")
        }
        if case .project = card.source {
            switch task.plan {
            case .day(let day): notes.append("planned for \(day.isoString)")
            case .week(let day): notes.append("planned for the week of \(calendar.startOfWeek(containing: day).isoString)")
            case nil: break
            }
        }
        if let due = task.dueDate { notes.append("due \(due.isoString)\(due < today ? ", late" : "")") }
        if let flag = task.priority { notes.append(flag.rawValue) }
        if task.stage != .todo { notes.append(task.stage.label.lowercased()) }
        return Self.line("\(task.text.prefix(160)) | \(notes.joined(separator: ", "))", upTo: 280)
    }

    // MARK: What needs no model

    /// A to-do that is late or due within two days with no day set for it. Desk can see that by
    /// itself, and small models get it wrong.
    func dueWithoutADay(asked: [Nudge], now: Date) -> Nudge? {
        let today = calendar.today(now: now)
        for card in openTodos(today) {
            guard let due = card.task.dueDate, calendar.days(from: today, to: due) <= 2,
                  card.task.stage != .waiting, card.task.stage != .doing, card.task.plannedDay(today: today) == nil else { continue }
            if case .day = card.source { continue }
            let day = max(today, calendar.adding(days: -1, to: due))
            let action = NudgeAction.plan(task: card.task.id, text: card.task.text, day: day)
            guard !NudgeRules.wasAsked(action, in: asked, now: now), isNeeded(action, now: now) else { continue }
            let when = due < today ? "It was due \(calendar.nearDayString(due, today: today))" : "It's due \(calendar.nearDayString(due, today: today))"
            return Nudge(action: action, why: "\(when), and no day is set for it.", createdAt: now, sources: [.todos])
        }
        return nil
    }

    /// The first idea of the latest screen recaps that wasn't taken up or asked about.
    func recapIdea(asked: [Nudge], now: Date) -> Nudge? {
        let today = calendar.today(now: now)
        for date in [today, calendar.adding(days: -1, to: today)] {
            for idea in screenDay(date)?.recap?.ideas ?? [] where !idea.isAdded {
                let action = NudgeAction.todo(text: idea.title, day: today, mail: nil, idea: NudgeIdea(id: idea.id, date: date))
                guard !NudgeRules.wasAsked(action, in: asked, now: now), isNeeded(action, now: now) else { continue }
                return Nudge(action: action, why: idea.why, createdAt: now, sources: [.recap])
            }
        }
        return nil
    }

    // MARK: Still worth asking?

    /// False when the desk has it already, or the moment has passed.
    func isNeeded(_ action: NudgeAction, now: Date) -> Bool {
        let today = calendar.today(now: now)
        switch action {
        case .todo(let text, _, let mail, _):
            return !store.boardLists(today: today).contains { list in
                list.tasks.contains { task in
                    if let mail, let link = task.mail { return link.account == mail.account && link.id == mail.id }
                    return !task.isDone && NudgeRules.isClose(task.text, text)
                }
            }
        case .event(let title, let day, let start, _):
            guard day > today || (day == today && start > calendar.minutesFromMidnight(now)) else { return false }
            let there = store.occurrences(on: day).map { ($0.displayTitle, $0.startMinutes) }
                + events(day...day).filter { !$0.isAllDay }.map { ($0.displayTitle, $0.startMinutes) }
            return !there.contains { $0.1 == start && NudgeRules.isClose($0.0, title) }
        case .plan(let id, _, let day):
            guard day >= today, let (task, source) = find(id, today), !task.isDone else { return false }
            return source != .day(day) && task.plan != .day(day)
        }
    }

    private func find(_ id: UUID, _ today: LocalDate) -> (TaskItem, TaskSource)? {
        for list in store.boardLists(today: today) {
            if let task = list.tasks.first(where: { $0.id == id }) { return (task, list.source) }
        }
        return nil
    }

    // MARK: Yes

    struct Done {
        /// What happened, in one line.
        var message: String
        var undo: @MainActor () -> Void
    }

    func perform(_ action: NudgeAction, now: Date) throws -> Done {
        let today = calendar.today(now: now)
        let store = store
        switch action {
        case .todo(let text, let day, let mail, let idea):
            var task = TaskItem(text: text)
            task.mail = mail
            let source = TaskSource.day(max(day, today)), id = task.id
            guard store.addTask(task, to: source) else { throw ToolFailure("The to-do could not be added.") }
            if let idea { markIdea(idea) }
            return Done(message: "Added to \(day <= today ? "today's to-dos" : "your to-dos for \(calendar.nearDayString(day, today: today))").") { [weak self] in
                guard let source = self?.find(id, today)?.1 else { return }
                store.editTasks(in: source) { $0.remove(id: id) }
            }
        case .event(let title, let day, let start, let end):
            guard isNeeded(action, now: now) else { throw ToolFailure("That time has passed, or it's on your calendar already.") }
            guard let made = store.createBlock(BlockDraft(title: title, date: day, startMinutes: start, endMinutes: end), undoName: "Add Event") else {
                throw ToolFailure("The event could not be added.")
            }
            return Done(message: "On your calendar, \(TimeFormat.range(made.startMinutes, made.endMinutes)).") {
                guard let there = store.occurrences(on: day).first(where: { $0.id == made.id }) else { return }
                store.delete(there, scope: .thisOccurrence)
            }
        case .plan(let id, _, let day):
            guard day >= today, let (task, source) = find(id, today), !task.isDone else { throw ToolFailure("That to-do is done or gone, or the day has passed.") }
            let before = task.plan
            let after = store.planTask(id, in: source, for: .day(day))
            return Done(message: "Planned for \(calendar.nearDayString(day, today: today)).") {
                if after == source { store.updateTask(id, in: source) { $0.plan = before } } else { store.moveTask(id, from: after, to: source) }
            }
        }
    }
}
