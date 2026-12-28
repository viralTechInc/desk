import Foundation

/// Tools over Desk's own calendar (the time blocks and weekly routines on Day and Week),
/// through the same `PlannerStore` the apps edit, so an added event shows at once, syncs, and
/// can be undone with ⌘Z. The calendars Desk reads from the system (Google, iCloud…) are
/// never written to.
enum CalendarTools {
    static let addName = "calendar_add"
    static let lookName = "calendar_look"
    private static let longestLook = 62

    /// Adding an event. It answers only with what it was given (or that this very event is
    /// already there), never with what else is on the calendar, so it can be offered in chats where the model may see nothing of Desk.
    static func add(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: addName,
                     description: "Put one event on the person's calendar in Desk (Day and Week). Call it once per event; for a list or a whole schedule, call it for each one. With repeat_on it becomes a weekly routine starting on that date.",
                     effect: .write,
                     schema: ToolSchema.object([
                        .string("title", "What the event is, short, in the person's words.", required: true),
                        .string("date", "The day, as YYYY-MM-DD.", required: true),
                        .string("start", "Start time on a 24-hour clock, as HH:MM.", required: true),
                        .string("end", "End time as HH:MM (24:00 for midnight). Leave out for one hour. An event can't go past midnight."),
                        .oneOf("category", BlockCategory.allCases.map(\.rawValue), "The color group that fits best; work when unsure."),
                        .string("note", "Details worth keeping: place, link, who, what to bring."),
                        .strings("repeat_on", "Only for weekly events: the days it repeats, from mon, tue, wed, thu, fri, sat, sun."),
                     ])) { args in
            let title = try args.require("title").trimmingCharacters(in: .whitespacesAndNewlines)
            let dateText = try args.require("date")
            let start = try minutes(try args.require("start"), "start")
            var end = min(start + 60, TimeRules.dayMinutes)
            if let given = args.string("end"), !given.isEmpty { end = try minutes(given, "end") }
            let finish = end
            guard end > start else {
                throw ToolFailure("“end” must be after “start” on the same day. For an event that goes past midnight, end it at 24:00 and add the rest on the next day.")
            }
            guard end - start >= TimeRules.minimumDuration else {
                throw ToolFailure("An event lasts at least \(TimeRules.minimumDuration) minutes.")
            }
            let group = try blockCategory(args.string("category"))
            let repeats = try weekdaySet(args.strings("repeat_on") ?? [])
            let note = args.string("note") ?? ""
            return try await MainActor.run { () throws -> ToolOutput in
                let day = try date(dateText, "date", store.calendar)
                let draft = BlockDraft(title: title, date: day, startMinutes: start, endMinutes: finish,
                                       category: group, note: note, weekdays: repeats)
                if !draft.isRecurring, store.occurrences(on: day).contains(where: {
                    $0.title == title && $0.startMinutes == start && $0.endMinutes == finish
                }) {
                    return ToolOutput("“\(title)” is already on the calendar at that time; nothing was added.")
                }
                guard let made = store.createBlock(draft, undoName: "Add Event") else {
                    throw ToolFailure("The event could not be added.")
                }
                let time = "\(clock(made.startMinutes))–\(clock(made.endMinutes))"
                let when = "\(store.calendar.weekday(of: made.date).fullName) \(made.date.isoString), \(time)"
                return ToolOutput(draft.isRecurring
                    ? "Added the weekly routine “\(title)” (\(repeats.summary(startingAt: store.calendar.firstWeekday))), first on \(when)."
                    : "Added “\(title)” on \(when).")
            }
        }
    }

    /// Reading what is already planned in Desk. Only for chats that may look at the person's Desk.
    static func look(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: lookName,
                     description: "List what is planned in Desk's calendar over some days (events and routines made in Desk; events from connected Google or iCloud calendars are not included).",
                     effect: .read,
                     schema: ToolSchema.object([
                        .string("from", "First day, as YYYY-MM-DD.", required: true),
                        .string("to", "Last day, as YYYY-MM-DD. Leave out for one day; at most \(longestLook) days."),
                     ])) { args in
            let fromText = try args.require("from")
            let toText = args.string("to") ?? ""
            return try await MainActor.run { () throws -> ToolOutput in
                let from = try date(fromText, "from", store.calendar)
                let to = toText.isEmpty ? from : try date(toText, "to", store.calendar)
                guard from <= to, store.calendar.days(from: from, to: to) < longestLook else {
                    throw ToolFailure("“to” must be on or after “from”, at most \(longestLook) days in all.")
                }
                let events: [JSONValue] = store.occurrences(in: from...to)
                    .sorted { ($0.date, $0.startMinutes) < ($1.date, $1.startMinutes) }
                    .map { occ in
                        ["title": .string(occ.displayTitle), "date": .string(occ.date.isoString),
                         "weekday": .string(store.calendar.weekday(of: occ.date).fullName),
                         "start": .string(clock(occ.startMinutes)), "end": .string(clock(occ.endMinutes)),
                         "category": .string(occ.category.rawValue), "note": .string(occ.note), "repeats": .bool(occ.isRecurring)]
                    }
                return .json(["events": .array(events)])
            }
        }
    }

    /// Today and the week ahead, put in front of the person's message so “tomorrow” and
    /// “Friday” land on the right day. (The standing instructions stay free of dates.)
    static func today(_ now: Date, calendar: DeskCalendar) -> String {
        let today = calendar.today(now: now)
        func named(_ d: LocalDate) -> String { "\(calendar.weekday(of: d).fullName) \(d.isoString)" }
        let ahead = (1...7).map { named(calendar.adding(days: $0, to: today)) }.joined(separator: ", ")
        return "(It is \(named(today)), \(clock(calendar.minutesFromMidnight(now))). Next days: \(ahead).)\n\n"
    }

    // MARK: Reading arguments

    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    static func minutes(_ text: String, _ key: String) throws -> Int {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0...24).contains(h), (0..<60).contains(m), h * 60 + m <= TimeRules.dayMinutes else {
            throw ToolFailure("“\(key)” must be a 24-hour time like 09:00 or 14:30. Got: \(text)")
        }
        return h * 60 + m
    }

    static func date(_ text: String, _ key: String, _ calendar: DeskCalendar) throws -> LocalDate {
        // The round trip turns away days that don't exist, like 2026-02-30.
        guard let d = LocalDate(isoString: text.trimmingCharacters(in: .whitespaces)), (1900...2200).contains(d.year),
              calendar.localDate(from: calendar.noon(d)) == d else {
            throw ToolFailure("“\(key)” must be a real day as YYYY-MM-DD. Got: \(text)")
        }
        return d
    }

    private static func blockCategory(_ text: String?) throws -> BlockCategory {
        guard let text, !text.isEmpty else { return .work }
        guard let found = BlockCategory.allCases.first(where: { $0.rawValue.lowercased() == text.lowercased() }) else {
            throw ToolFailure("“category” must be one of: \(BlockCategory.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return found
    }

    private static func weekdaySet(_ names: [String]) throws -> WeekdaySet {
        WeekdaySet(try names.map { name in
            let n = name.lowercased().trimmingCharacters(in: .whitespaces)
            guard n.count >= 3, let day = Weekday.allCases.first(where: { $0.fullName.lowercased().hasPrefix(n) }) else {
                throw ToolFailure("“repeat_on” must list days like mon, tue, wed. Got: \(name)")
            }
            return day
        })
    }
}
