import SwiftUI

/// A month at a glance: one dot per block under each day, and a card previewing the day
/// the Day tab is on. Tapping a day opens it.
struct MonthScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let calendar = model.calendar
        let weeks = calendar.monthGrid(containing: model.month)
        let range = (weeks.first?.first ?? model.month)...(weeks.last?.last ?? model.month)
        let blocksByDay = Dictionary(grouping: model.occurrences(in: range), by: \.date)
        let eventsByDay = Dictionary(grouping: model.events(in: range), by: \.date)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DeskHeader(
                    title: calendar.monthName(model.month),
                    titleMuted: String(model.month.year),
                    previousLabel: "Previous month", nextLabel: "Next month",
                    onPrevious: { model.stepMonth(-1) }, onNext: { model.stepMonth(1) }
                ) {
                    Button { model.goToToday() } label: {
                        Chip(text: "Today", color: DeskTheme.accentBlue)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityHint("Shows this month")
                    SubtitleText(text: model.viewedPartner.map { "Viewing \($0.possessive) month" } ?? "Tap a day to open it")
                }

                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(Array(Weekday.ordered(startingAt: calendar.firstWeekday).enumerated()), id: \.offset) { _, weekday in
                            Text(weekday.letter)
                                .font(DeskFont.weekday)
                                .tracking(0.66)
                                .foregroundStyle(DeskTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel(weekday.fullName)
                        }
                    }
                    .padding(.bottom, 8)

                    ForEach(weeks, id: \.first) { week in
                        Rule()
                        HStack(spacing: 0) {
                            ForEach(week, id: \.self) { day in
                                DayCell(day: day, blocks: blocksByDay[day] ?? [], events: eventsByDay[day] ?? [])
                            }
                        }
                    }
                }

                DayPreviewCard(date: model.selectedDate)
            }
            .padding(.horizontal, DeskTheme.margin)
            .padding(.top, 6)
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
    }
}

/// One day of the grid: its number (today in a coral disc) over up to four dots: a filled
/// one per block, then a ring per calendar event.
private struct DayCell: View {
    @Environment(AppModel.self) private var model
    let day: LocalDate
    let blocks: [EventOccurrence]
    let events: [ExternalEvent]

    var body: some View {
        let today = model.today
        let inMonth = day.month == model.month.month && day.year == model.month.year
        let isToday = day == today
        let isSelected = day == model.selectedDate && !isToday && inMonth
        let color: Color = !inMonth ? DeskTheme.textTertiary : (day < today ? DeskTheme.textSecondary : DeskTheme.textPrimary)

        Button {
            model.open(day)
        } label: {
            VStack(spacing: 6) {
                Text("\(day.day)")
                    .font(DeskFont.serifBody.weight(isToday ? .medium : .regular))
                    .foregroundStyle(isToday ? DeskTheme.onNow : color)
                    .frame(width: 30, height: 30)
                    .background(isToday ? DeskTheme.accentNow : .clear, in: Circle())
                    .overlay {
                        if isSelected { Circle().strokeBorder(DeskTheme.borderStrong, lineWidth: 1) }
                    }
                HStack(spacing: 3) {
                    if inMonth {
                        ForEach(blocks.prefix(4)) { block in
                            Circle().fill(block.category.tone).frame(width: 5, height: 5)
                        }
                        ForEach(events.prefix(max(4 - blocks.count, 0))) { event in
                            Circle().strokeBorder(event.color, lineWidth: 1.2).frame(width: 5, height: 5)
                        }
                    }
                }
                .frame(width: 30, height: 6)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!inMonth)
        .accessibilityLabel("\(model.calendar.previewTitle(day)), \(DeskFormat.count(blocks.count, "block", "blocks"))\(events.isEmpty ? "" : ", " + DeskFormat.count(events.count, "calendar event", "calendar events"))")
        .accessibilityAddTraits(isToday ? .isSelected : [])
    }
}

/// The selected day in brief: its first two priorities and how the schedule looks.
private struct DayPreviewCard: View {
    @Environment(AppModel.self) private var model
    let date: LocalDate

    var body: some View {
        let priorities = model.page(for: date).priorities.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

        Button {
            model.open(date)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(model.calendar.previewTitle(date))
                        .font(DeskFont.previewTitle)
                        .foregroundStyle(DeskTheme.textPrimary)
                    Spacer(minLength: 8)
                    Text("Open ›")
                        .font(DeskFont.link)
                        .foregroundStyle(DeskTheme.accentBlue)
                }
                ForEach(Array(priorities.prefix(2).enumerated()), id: \.offset) { index, text in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1).")
                            .font(DeskFont.serifNote)
                            .foregroundStyle(DeskTheme.textTertiary)
                        Text(text)
                            .font(DeskFont.note)
                            .foregroundStyle(DeskTheme.textPrimary)
                    }
                }
                // A long block title gives way before the time does.
                HStack(spacing: 0) {
                    Text(scheduleLine.lead)
                    if let time = scheduleLine.time {
                        Text(" at \(time)").fixedSize()
                    }
                }
                .font(DeskFont.note)
                .foregroundStyle(DeskTheme.textSecondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .surfaceCard()
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(PressableStyle())
        .accessibilityHint("Opens this day")
    }

    /// "4 blocks · next: Deep work" + "7:00 PM" (today), "3 blocks · first: Gym" + "7:00 AM" (later days).
    private var scheduleLine: (lead: String, time: String?) {
        let blocks = model.occurrences(on: date)
        let events = model.events(on: date)
        guard !blocks.isEmpty || !events.isEmpty else { return ("No blocks", nil) }
        let count = [blocks.isEmpty ? nil : DeskFormat.count(blocks.count, "block", "blocks"),
                     events.isEmpty ? nil : DeskFormat.count(events.count, "event", "events")]
            .compactMap { $0 }.joined(separator: " · ")
        let status = model.upNext(on: date)
        if date == model.today {
            if let current = status.current {
                return ("\(count) · now: \(current.title)", nil)
            }
            if let next = status.upcoming.first {
                return ("\(count) · next: \(next.title)", TimeFormat.clock(next.startMinutes))
            }
        } else if date > model.today, let first = status.upcoming.first {
            return ("\(count) · first: \(first.title)", TimeFormat.clock(first.startMinutes))
        }
        return (count, nil)
    }
}
