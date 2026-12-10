#if DEBUG
import Foundation
import SwiftData
import SwiftUI

/// The design file's sample content, for looking at the app next to the Figma frames:
/// launch a Debug build with `DESK_DEMO=1` (and `DESK_DEMO_TIME=18:35` for the frames' clock).
/// Everything lives in memory and is gone when the app quits; the real planner is not opened.
enum DemoContent {
    @MainActor
    static func model(time: String?) throws -> AppModel {
        let calendar = DeskCalendar()
        let real = Date()
        let frozen: Date? = time.flatMap(TimeFormat.parse).map {
            calendar.date(calendar.today(now: real), minutesFromMidnight: $0)
        }
        let clock: @Sendable () -> Date = { frozen ?? Date() }
        let today = calendar.today(now: clock())

        let store = PlannerStore(container: try DeskSchema.container(inMemory: true), calendar: calendar, now: clock)
        store.insert(mine(today: today, calendar: calendar, now: real))
        try store.context.save()
        store.afterBulkChange()
        seedProjects(store)

        let davina = PartnerSnapshot(id: "demo-davina", name: "Davina", updatedAt: real,
                                     document: partner(today: today, calendar: calendar, now: real))
        let partners = PartnerLink(demo: [davina], myName: "Louis-David")
        let events = calendarEvents(today: today)
        return AppModel(store: store, partners: partners,
                        sampleEvents: { range in events.filter { range.contains($0.date) } }, clock: clock)
    }

    /// A few events as the iPhone's calendars would give them, so the demo shows how they look.
    private static func calendarEvents(today: LocalDate) -> [ExternalEvent] {
        func event(_ title: String, _ start: Int, _ end: Int, calendar: String, color: Color,
                   allDay: Bool = false, call: String? = nil) -> ExternalEvent {
            ExternalEvent(id: "demo:\(title)", eventIdentifier: "demo:\(title)", date: today, title: title,
                          startMinutes: start, endMinutes: end, isAllDay: allDay,
                          continuesFromPreviousDay: false, continuesIntoNextDay: false,
                          calendarID: calendar, calendarTitle: calendar, sourceTitle: "iCloud", color: color,
                          location: nil, isBusy: true,
                          conference: call.flatMap { URL(string: $0) }.flatMap(ConferenceLinkDetector.classify))
        }
        let work = Color(red: 0.36, green: 0.42, blue: 0.75)
        let home = Color(red: 0.80, green: 0.47, blue: 0.20)
        return [
            event("Davina’s birthday", 0, TimeRules.dayMinutes, calendar: "Home", color: home, allDay: true),
            event("Standup", h(9, 30), h(10), calendar: "Work", color: work, call: "https://meet.google.com/abc-defg-hij"),
            event("Call with Priya", h(14), h(14, 30), calendar: "Work", color: work, call: "https://zoom.us/j/1234567890"),
            event("Dinner at Mom’s", h(18), h(18, 45), calendar: "Home", color: home),
        ]
    }

    private static func h(_ hour: Int, _ minute: Int = 0) -> Int { hour * 60 + minute }

    /// A folder and a few projects, so the Projects tab has something to show.
    @MainActor
    private static func seedProjects(_ store: PlannerStore) {
        if let launch = store.createProject(title: "Launch the iPhone app") {
            store.setProjectTasks([TaskItem(text: "TestFlight build"), TaskItem(text: "App Store screenshots"),
                                   TaskItem(text: "Write the release notes")], for: launch.id)
            store.setProjectNotes("Keep it calm. One planner on the Mac and the iPhone.", for: launch.id)
        }
        guard let home = store.createFolder(named: "Home") else { return }
        if let kitchen = store.createProject(title: "Kitchen shelves", in: home.id) {
            store.setProjectTasks([TaskItem(text: "Measure the wall"), TaskItem(text: "Order the brackets")], for: kitchen.id)
        }
        store.createProject(title: "Summer trip", in: home.id)
    }

    private static func block(_ date: LocalDate, _ title: String, _ start: Int, _ end: Int, _ category: BlockCategory,
                              now: Date) -> BlockRecord {
        BlockRecord(id: UUID(), date: date, title: title, startMinutes: start, endMinutes: end, category: category,
                    note: "", createdAt: now, updatedAt: now)
    }

    /// Categories here are picked for their colour so the screens match the frames
    /// (the frames' coral deep-work block is "fitness" red, its sage gym block "personal" green).
    private static func mine(today: LocalDate, calendar: DeskCalendar, now: Date) -> BackupDocument {
        var blocks = [
            block(today, "Client work — landing page copy", h(13, 30), h(15), .work, now: now),
            block(today, "Gym — push day", h(15, 30), h(16, 30), .personal, now: now),
            block(today, "Inbox zero", h(17), h(17, 45), .admin, now: now),
            block(today, "Deep work — Desk iOS", h(19), h(21), .fitness, now: now),
            block(today, "Read & wind down", h(21, 30), h(22), .personal, now: now),
        ]
        // A scattering of blocks across the month so the month grid has its dots.
        let tones: [BlockCategory] = [.fitness, .personal, .admin, .work]
        let first = calendar.startOfMonth(containing: today)
        let last = calendar.adding(days: -1, to: calendar.adding(months: 1, to: first))
        for day in calendar.days(in: first...last) where day != today {
            let count = [3, 3, 2, 1, 4, 3, 1, 0, 4, 3, 2, 1, 4, 2, 1][(day.day * 7 + day.month) % 15]
            for i in 0..<count {
                blocks.append(block(day, ["Deep work", "Gym", "Admin", "Calls"][i], h(9 + i * 3), h(10 + i * 3),
                                    tones[(day.day + i) % tones.count], now: now))
            }
        }
        let since = calendar.adding(days: -20, to: today)
        let habits = ["Meds", "Walk 30 min", "Read 20 pages", "Inbox zero"].enumerated().map { i, text in
            HabitRecord(text: text, sortOrder: i, startsOn: since, createdAt: now)
        }
        let page = PageRecord(
            date: today,
            priorities: ["Finish Desk iPhone mockups", "Send the project proposal"],
            brainDump: "Idea — lock-screen widget that shows the current block and a countdown to the next one.",
            tasks: [
                TaskItem(text: "Email accountant about Q4 filings"),
                TaskItem(text: "Order PLA filament", isDone: true, doneAt: now, doneOn: today.key),
                TaskItem(text: "Book barber for Saturday"),
            ],
            habits: habits.prefix(2).map { HabitCheck(id: $0.id, text: $0.text, doneAt: now) },
            createdAt: now, updatedAt: now)
        var doc = BackupDocument(exportedAt: now, timeZone: calendar.timeZone.identifier, pages: [page], weeks: [],
                                 blocks: blocks, rules: [], overrides: [])
        doc.habits = habits
        return doc
    }

    private static func partner(today: LocalDate, calendar: DeskCalendar, now: Date) -> BackupDocument {
        let page = PageRecord(
            date: today,
            priorities: ["Finalize holiday gift list", "Call mom back", "Prep Monday presentation"],
            brainDump: "Weekend idea — brunch at the market, then the bookstore.",
            tasks: [
                TaskItem(text: "Return the jacket"),
                TaskItem(text: "Groceries for Sunday", isDone: true, doneAt: now, doneOn: today.key),
                TaskItem(text: "Renew gym membership"),
            ],
            createdAt: now, updatedAt: now)
        let blocks = [
            block(today, "Team sync", h(10), h(11), .work, now: now),
            block(today, "Pilates", h(19, 30), h(20, 30), .personal, now: now),
            block(today, "Dinner together", h(21), h(22), .relationships, now: now),
        ]
        return BackupDocument(exportedAt: now, timeZone: calendar.timeZone.identifier, pages: [page], weeks: [],
                              blocks: blocks, rules: [], overrides: [])
    }
}
#endif
