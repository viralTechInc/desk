import SwiftUI

/// Which of the iPhone's calendars show in Desk. Every calendar is on until switched off here.
struct CalendarsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let service = model.calendars
        NavigationStack {
            DeskForm {
                switch service.access {
                case .authorized:
                    if service.calendars.isEmpty {
                        Section {
                            Text("No calendars on this iPhone yet.")
                                .foregroundStyle(DeskTheme.textSecondary)
                        }
                    }
                    ForEach(Array(service.calendarsBySource.enumerated()), id: \.offset) { _, group in
                        Section(group.source) {
                            ForEach(group.calendars) { calendar in
                                Toggle(isOn: Binding {
                                    service.isEnabled(calendar)
                                } set: { isOn in
                                    service.setEnabled(isOn, for: calendar)
                                }) {
                                    HStack(spacing: 10) {
                                        Circle().fill(calendar.color).frame(width: 10, height: 10)
                                        Text(calendar.title)
                                            .foregroundStyle(DeskTheme.textPrimary)
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        if !service.calendars.isEmpty {
                            Button("Show All") { service.setAll(enabled: true) }
                            Button("Hide All") { service.setAll(enabled: false) }
                        }
                    } footer: {
                        Text("Desk shows the calendars set up on this iPhone and never changes them. To add a Google, Outlook or other account, open the Settings app → Apps → Calendar → Calendar Accounts.")
                    }

                case .notDetermined:
                    Section {
                        Button("Show My Calendars…") {
                            Task { await service.requestAccess() }
                        }
                    } footer: {
                        Text("Desk asks the iPhone for your calendars so their events appear beside your time blocks. It only reads them, and nothing leaves the phone.")
                    }

                case .denied, .restricted, .writeOnly:
                    Section {
                        Text("Desk isn’t allowed to read your calendars.")
                            .foregroundStyle(DeskTheme.textSecondary)
                        Button("Open Settings") { service.openSystemPrivacySettings() }
                    } footer: {
                        Text("In Settings, tap Calendars and choose Full Access.")
                    }
                }

                if let problem = service.lastError {
                    Section {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Calendars")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
        .tint(DeskTheme.accentBlue)
    }
}
