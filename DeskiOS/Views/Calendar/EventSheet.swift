import SwiftUI

/// A calendar event's details. Desk only reads calendars, so there is nothing to edit here:
/// join the call, or open the event's day in the Calendar app.
struct EventSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let event: ExternalEvent

    var body: some View {
        NavigationStack {
            DeskForm {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(event.displayTitle)
                            .font(DeskFont.previewTitle)
                            .foregroundStyle(DeskTheme.textPrimary)
                        Text(when)
                            .font(DeskFont.note)
                            .foregroundStyle(DeskTheme.textSecondary)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    LabeledContent("Calendar") {
                        HStack(spacing: 6) {
                            Circle().fill(event.color).frame(width: 8, height: 8)
                            Text(event.calendarTitle)
                        }
                    }
                    if let place {
                        LabeledContent("Location", value: place)
                    }
                }

                Section {
                    if let link = event.conference {
                        Button("Join \(link.service.label)", systemImage: "video") {
                            model.calendars.join(link)
                        }
                    }
                    Button("Open in Calendar", systemImage: "calendar") {
                        model.calendars.openInCalendar(event, calendar: model.calendar)
                    }
                } footer: {
                    Text("This comes from a calendar on your iPhone. Desk shows it and never changes it.")
                }
            }
            .navigationTitle("Calendar Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(DeskTheme.accentBlue)
    }

    /// "Friday, Dec 4 · all day", "Friday, Dec 4 · 4:30 – 5:00 PM · 30m".
    private var when: String {
        let day = model.calendar.previewTitle(event.date)
        if event.isAllDay { return "\(day) · all day" }
        return "\(day) · \(DeskFormat.range(event.startMinutes, event.endMinutes)) · \(DeskFormat.duration(event.durationMinutes))"
    }

    /// The location, unless it is only the call's link (the Join button covers that).
    private var place: String? {
        guard let text = event.location?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if let link = event.conference, text.contains(link.url.host ?? "\u{0}") { return nil }
        return text
    }
}
