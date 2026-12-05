import SwiftUI

/// One day: the header, the Plan | Schedule switch, and the half that is selected.
/// Plan scrolls as one page; Schedule keeps the header still and scrolls the hours under it.
struct DayScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let date = model.selectedDate

        switch model.dayMode {
        case .plan:
            ScrollView {
                VStack(alignment: .leading, spacing: DeskTheme.sectionGap) {
                    header(for: date)
                    ModeSwitch(selection: $model.dayMode)
                    PlanPage(page: model.page(for: date), date: date)
                }
                .padding(.horizontal, DeskTheme.margin)
                .padding(.top, 6)
                .padding(.bottom, DeskTheme.tabBarClearance)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)

        case .schedule:
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: DeskTheme.sectionGap) {
                    header(for: date)
                    ModeSwitch(selection: $model.dayMode)
                }
                .padding(.horizontal, DeskTheme.margin)
                .padding(.top, 6)
                .padding(.bottom, DeskTheme.sectionGap)

                SchedulePage(date: date)
            }
        }
    }

    private func header(for date: LocalDate) -> some View {
        let calendar = model.calendar
        return DeskHeader(
            title: calendar.weekdayName(date) + ",",
            titleMuted: calendar.monthAndDay(date),
            previousLabel: "Previous day", nextLabel: "Next day",
            onPrevious: { model.stepDay(-1) }, onNext: { model.stepDay(1) }
        ) {
            if date == model.today {
                Chip(text: "Today", color: model.ownerAccent)
            } else {
                Button { model.goToToday() } label: {
                    Chip(text: "Today", color: DeskTheme.accentBlue)
                }
                .buttonStyle(PressableStyle())
                .accessibilityHint("Goes back to today")
            }
            SubtitleText(text: subtitle(for: date))
        }
    }

    /// "3 priorities · 4 blocks", "Drag on the grid to block time", "Viewing Davina’s day";
    /// on any other day it starts with how far away that day is.
    private func subtitle(for date: LocalDate) -> String {
        var parts: [String] = []
        if date != model.today, let relative = model.calendar.subtitleString(date, today: model.today) {
            parts.append(relative)
        }
        if let partner = model.viewedPartner {
            parts.append("Viewing \(partner.possessive) day")
        } else if model.dayMode == .schedule {
            parts.append("Drag on the grid to block time")
        } else {
            let priorities = model.page(for: date).priorities.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
            let blocks = model.occurrences(on: date).count
            let events = model.events(on: date).count
            parts.append(DeskFormat.count(priorities, "priority", "priorities"))
            parts.append(DeskFormat.count(blocks, "block", "blocks"))
            if events > 0 { parts.append(DeskFormat.count(events, "event", "events")) }
        }
        return parts.joined(separator: " · ")
    }
}
