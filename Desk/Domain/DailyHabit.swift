import Foundation

// The "Every day" checklist: things done every day (meds, a walk, inbox zero), kept as one
// list and ticked off day by day.
//
// - The list itself is a set of `HabitRecord`s. Each shows from the day it was added
//   (`startsOn`); removing one ends it the day before (`endsAfter`), so days already gone keep
//   it, while one added and removed the same day is simply deleted.
// - A day keeps only what was ticked off on it (`HabitCheck`, with the text it had then), so
//   two devices ticking different things on the same day never overwrite each other.
// - What a day shows is derived: the habits current on that day, each ticked if the day has a
//   check for it (in the check's own words), then ticks whose habit has since gone.

/// One thing on the "Every day" list.
struct HabitRecord: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var text: String
    /// Position in the list; new habits go last.
    var sortOrder: Int
    /// The first day the habit appears on.
    var startsOn: LocalDate
    /// The last day it appears on; nil while it is still on the list.
    var endsAfter: LocalDate?
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), text: String, sortOrder: Int, startsOn: LocalDate, endsAfter: LocalDate? = nil,
         createdAt: Date, updatedAt: Date? = nil) {
        self.id = id
        self.text = text
        self.sortOrder = sortOrder
        self.startsOn = startsOn
        self.endsAfter = endsAfter
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    func isCurrent(on day: LocalDate) -> Bool {
        startsOn <= day && (endsAfter.map { day <= $0 } ?? true)
    }

    /// Still on the list from `today` on (what the list editor shows).
    func isOnList(from today: LocalDate) -> Bool {
        endsAfter.map { today <= $0 } ?? true
    }
}

/// A habit ticked off on one day, with the words it had when it was ticked.
struct HabitCheck: Codable, Hashable, Sendable, Identifiable {
    /// The habit's id.
    var id: UUID
    var text: String
    var doneAt: Date
}

/// One line of a day's checklist, as shown.
struct HabitLine: Hashable, Sendable, Identifiable {
    var id: UUID
    var text: String
    var isDone: Bool
}

enum DailyChecklist {
    /// List order: position, then age, then id, so every device agrees.
    static func sorted(_ habits: [HabitRecord]) -> [HabitRecord] {
        habits.sorted { ($0.sortOrder, $0.createdAt, $0.id.uuidString) < ($1.sortOrder, $1.createdAt, $1.id.uuidString) }
    }

    /// What `day` shows: its current habits in list order, ticked where the day has a check,
    /// then checks whose habit is no longer current there, in the order they were ticked.
    static func lines(on day: LocalDate, habits: [HabitRecord], checks: [HabitCheck]) -> [HabitLine] {
        let byID = Dictionary(checks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var shown: Set<UUID> = []
        var lines: [HabitLine] = []
        for habit in sorted(habits) where habit.isCurrent(on: day) {
            shown.insert(habit.id)
            if let check = byID[habit.id] {
                lines.append(HabitLine(id: habit.id, text: check.text, isDone: true))
            } else {
                lines.append(HabitLine(id: habit.id, text: habit.text, isDone: false))
            }
        }
        let gone = checks.filter { !shown.contains($0.id) }
            .sorted { ($0.doneAt, $0.id.uuidString) < ($1.doneAt, $1.id.uuidString) }
        lines += gone.map { HabitLine(id: $0.id, text: $0.text, isDone: true) }
        return lines
    }

    /// A day's checks after ticking `id` off, or back on. Unknown ids change nothing.
    static func toggling(_ id: UUID, on day: LocalDate, habits: [HabitRecord], checks: [HabitCheck], now: Date) -> [HabitCheck] {
        if checks.contains(where: { $0.id == id }) {
            return checks.filter { $0.id != id }
        }
        guard let habit = habits.first(where: { $0.id == id && $0.isCurrent(on: day) }) else { return checks }
        // Whole seconds: the page stores dates as ISO text, and a check must read back exactly
        // as it was written or sync would see it as edited.
        let at = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        return (checks + [HabitCheck(id: id, text: habit.text, doneAt: at)])
            .sorted { ($0.doneAt, $0.id.uuidString) < ($1.doneAt, $1.id.uuidString) }
    }
}

extension Array where Element == HabitCheck {
    /// JSON for the page row; `nil` when nothing was ticked.
    var storageJSON: String? {
        guard !isEmpty, let data = try? Self.encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func fromStorage(_ json: String?) -> [HabitCheck] {
        guard let json, let data = json.data(using: .utf8) else { return [] }
        return (try? decoder.decode([HabitCheck].self, from: data)) ?? []
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
