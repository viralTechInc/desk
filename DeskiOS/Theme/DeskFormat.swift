import Foundation

/// How the phone words dates and times. Clock times follow the device's 12/24-hour setting
/// through the shared `TimeFormat`.
enum DeskFormat {
    /// "7:00 – 9:00 PM", "11:30 AM – 1:00 PM", "19:00 – 21:00".
    static func range(_ start: Int, _ end: Int) -> String {
        let to = TimeFormat.clock(end)
        var from = TimeFormat.clock(start)
        // Same half of the day: say AM/PM once, after the end time.
        if !TimeFormat.uses24Hour, (start < 720) == (end % 1440 < 720) {
            from = from.replacingOccurrences(of: " AM", with: "").replacingOccurrences(of: " PM", with: "")
        }
        return "\(from) – \(to)"
    }

    /// "2h", "45m", "1h 30m".
    static func duration(_ minutes: Int) -> String { ScheduleMerger.short(minutes) }

    /// The now line's label: "6:35" (no AM/PM; the hour labels beside it carry that).
    static func bareClock(_ minutes: Int) -> String {
        TimeFormat.clock(minutes).replacingOccurrences(of: " AM", with: "").replacingOccurrences(of: " PM", with: "")
    }

    /// "in 25 min", "in 2h 5m".
    static func until(_ minutes: Int) -> String {
        minutes < 60 ? "in \(max(minutes, 1)) min" : "in \(ScheduleMerger.short(minutes))"
    }

    /// Under a calendar event's title: "4:30 – 5:00 PM · Work", or the time alone when short.
    static func eventDetail(_ event: ExternalEvent, isCompact: Bool = false) -> String {
        let time = range(event.startMinutes, event.endMinutes)
        return isCompact || event.calendarTitle.isEmpty ? time : "\(time) · \(event.calendarTitle)"
    }

    static func count(_ n: Int, _ singular: String, _ plural: String) -> String {
        "\(n) \(n == 1 ? singular : plural)"
    }

    /// Up to two letters for an avatar: "Louis-David" → "LD", "Davina" → "D".
    static func initials(_ name: String) -> String {
        let parts = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" })
        return parts.prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined()
    }
}

extension DeskCalendar {
    private func string(_ date: LocalDate, template: String) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = calendar.locale
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: noon(date))
    }

    /// "Thursday"
    func weekdayName(_ date: LocalDate) -> String { string(date, template: "EEEE") }
    /// "November 26"
    func monthAndDay(_ date: LocalDate) -> String { string(date, template: "MMMMd") }
    /// "November"
    func monthName(_ date: LocalDate) -> String { string(date, template: "MMMM") }
    /// "Thursday, Nov 26"
    func previewTitle(_ date: LocalDate) -> String { string(date, template: "EEEEMMMd") }

    func startOfMonth(containing date: LocalDate) -> LocalDate {
        LocalDate(year: date.year, month: date.month, day: 1)
    }

    func adding(months: Int, to date: LocalDate) -> LocalDate {
        let shifted = calendar.date(byAdding: .month, value: months, to: noon(date)) ?? noon(date)
        return localDate(from: shifted)
    }

    /// The weeks a month's grid shows: whole weeks from the one holding the 1st to the one
    /// holding the last day, so leading and trailing days of the neighbouring months fill in.
    func monthGrid(containing date: LocalDate) -> [[LocalDate]] {
        let first = startOfMonth(containing: date)
        let last = adding(days: -1, to: adding(months: 1, to: first))
        var weeks: [[LocalDate]] = []
        var start = startOfWeek(containing: first)
        while start <= last {
            weeks.append((0..<7).map { adding(days: $0, to: start) })
            start = adding(days: 7, to: start)
        }
        return weeks
    }
}
