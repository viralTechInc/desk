import SwiftUI

/// One slim line over the day's hours: its all-day events, and the way in to choosing
/// calendars. Until Desk may read the iPhone's calendars it is the invitation to connect them.
struct CalendarBar: View {
    @Environment(AppModel.self) private var model
    let date: LocalDate

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DeskTheme.textSecondary)
                .accessibilityHidden(true)

            switch model.calendarAccess {
            case .authorized:
                let allDay = ScheduleMerger.allDay(model.events(on: date))
                if allDay.isEmpty {
                    Text(summary)
                        .font(DeskFont.subtitle)
                        .foregroundStyle(DeskTheme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(allDay) { event in
                                Button { model.shownEvent = event } label: { AllDayChip(event: event) }
                                    .buttonStyle(PressableStyle())
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                link("Calendars ›") { model.showsCalendars = true }
                    .accessibilityLabel("Choose calendars")

            case .notDetermined:
                link("Show my calendar here") { model.connectCalendars() }
                Spacer(minLength: 0)

            case .denied, .restricted, .writeOnly:
                Text("Calendar access is off")
                    .font(DeskFont.subtitle)
                    .foregroundStyle(DeskTheme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                link("Open Settings ›") { model.connectCalendars() }
            }
        }
        .frame(height: 28)
    }

    /// "4 calendars", "No calendars shown", "No calendars on this iPhone".
    private var summary: String {
        let all = model.calendars.calendars
        if all.isEmpty { return "No all-day events" }
        let shown = model.calendars.enabledCalendarIDs.count
        return shown == 0 ? "No calendars shown" : "\(DeskFormat.count(shown, "calendar", "calendars")) · nothing all day"
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DeskFont.link)
                .foregroundStyle(DeskTheme.accentBlue)
                .lineLimit(1)
                .fixedSize()
                // The line is slim, the finger is not: a full-height target around the words.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

/// An all-day event in the calendar line: the calendar's colour as a dot, then the title.
private struct AllDayChip: View {
    let event: ExternalEvent

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(event.color).frame(width: 6, height: 6)
            Text(event.displayTitle)
                .font(.caption.weight(.medium))
                .foregroundStyle(DeskTheme.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(event.color.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(event.color.opacity(0.5), lineWidth: 1))
        .accessibilityLabel("All day, \(event.displayTitle)")
    }
}
