import SwiftUI

/// The month at a glance: whole weeks, each day listing its calendar events and blocks.
/// Click a block to edit it, a day's number (or double-click the day) to open that day.
struct MonthView: View {
    /// When set, shows that partner's month instead of mine and nothing can be edited.
    var partner: PartnerDesk? = nil

    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Environment(CalendarService.self) private var calendarService
    @Environment(SharingService.self) private var sharing

    var body: some View {
        let _ = store.revision
        let _ = calendarService.revision
        let _ = sharing.revision
        let weeks = appState.monthWeeks
        let entries = entriesByDay(in: weeks[0][0]...weeks[weeks.count - 1][6])

        VStack(alignment: .leading, spacing: 0) {
            PageHeader(bottomPadding: partner == nil ? 14 : 4) { MonthHeading() }
            if let partner {
                PartnerBadge(partner: partner)
                    .padding(.horizontal, Theme.margin)
                    .padding(.bottom, 14)
            }

            VStack(spacing: 0) {
                weekdayRow
                GeometryReader { geo in
                    let rowHeight = geo.size.height / CGFloat(weeks.count)
                    VStack(spacing: 0) {
                        ForEach(weeks, id: \.[0]) { week in
                            HStack(spacing: 0) {
                                ForEach(Array(week.enumerated()), id: \.element) { column, day in
                                    MonthDayCell(day: day, column: column,
                                                 inMonth: day.month == appState.selectedDate.month,
                                                 entries: entries[day] ?? [],
                                                 capacity: MonthLayout.capacity(rowHeight: rowHeight),
                                                 readOnlyOwner: partner?.name)
                                }
                            }
                            .frame(height: rowHeight)
                        }
                    }
                }
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, Theme.pageBottom)
        }
    }

    private var weekdayRow: some View {
        HStack(spacing: 0) {
            ForEach(Weekday.ordered(startingAt: appState.calendar.firstWeekday), id: \.self) { weekday in
                Text(weekday.shortName.uppercased())
                    .font(Theme.sectionLabel).tracking(0.8)
                    .foregroundStyle(Theme.inkMuted)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(weekday.fullName)
            }
        }
        .padding(.vertical, 10)
    }

    /// The same sources as the Week grid, with each day's all-day events first.
    private func entriesByDay(in range: ClosedRange<LocalDate>) -> [LocalDate: [ScheduleEntry]] {
        let blocks: [EventOccurrence]
        let external: [ExternalEvent]
        if let partner {
            blocks = partner.occurrences(in: range, calendar: appState.calendar)
            external = partner.calendarEvents(in: range, calendar: appState.calendar)
        } else {
            blocks = store.occurrences(in: range)
            external = calendarService.events(in: range, calendar: appState.calendar)
                + sharing.partnerEvents(in: range, calendar: appState.calendar)
        }
        let all = ScheduleMerger.allDay(external).map(ScheduleEntry.external)
            + ScheduleMerger.timedEntries(blocks: blocks, external: external)
        return Dictionary(grouping: all, by: \.date)
    }
}

/// "December 2026" with a quiet "This month" beside it when today is in it.
struct MonthHeading: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let shown = appState.selectedDate, today = appState.today
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(appState.calendar.monthString(containing: shown))
                .font(Theme.weekHeading)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("monthHeading")
            if shown.month == today.month && shown.year == today.year {
                Text("This month").font(Theme.caption).foregroundStyle(Theme.inkMuted)
            }
        }
    }
}

/// How many entries fit in a day of the grid, and which ones show.
enum MonthLayout {
    static let headerHeight: CGFloat = 30
    static let chipHeight: CGFloat = 18
    static let chipSpacing: CGFloat = 2

    static func capacity(rowHeight: CGFloat) -> Int {
        max(1, Int((rowHeight - headerHeight) / (chipHeight + chipSpacing)))
    }

    /// The first entries that fit. The pinned one (whose editor is open) always shows, in the
    /// last place if need be, because its popover hangs from it.
    static func visible(_ entries: [ScheduleEntry], capacity: Int, pinnedID: String?) -> [ScheduleEntry] {
        let shown = Array(entries.prefix(capacity))
        guard let pinnedID, let pinned = entries.first(where: { $0.id == pinnedID }),
              !shown.contains(where: { $0.id == pinnedID }) else { return shown }
        return Array(shown.dropLast()) + [pinned]
    }
}

private struct MonthDayCell: View {
    let day: LocalDate
    let column: Int
    let inMonth: Bool
    let entries: [ScheduleEntry]
    let capacity: Int
    let readOnlyOwner: String?

    @Environment(AppState.self) private var appState
    @Environment(AppSettings.self) private var settings
    @Environment(AppActions.self) private var actions
    @Environment(PlannerStore.self) private var store
    @Environment(CalendarService.self) private var calendarService
    /// The read-only entry (calendar event or partner's block) whose details are open.
    @State private var detailID: String?

    private var popoverEdge: Edge { column >= 5 ? .leading : .trailing }

    var body: some View {
        let shown = MonthLayout.visible(entries, capacity: capacity, pinnedID: appState.editingOccurrenceID)
        ZStack(alignment: .topLeading) {
            background
            VStack(alignment: .leading, spacing: MonthLayout.chipSpacing) {
                header(hidden: entries.count - shown.count)
                ForEach(shown) { entry in
                    chip(entry)
                        .pencilledOut(settings.shadeElapsed && day < appState.today)
                }
            }
            .padding(.horizontal, 4)
            .opacity(inMonth ? 1 : 0.45)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .overlay(alignment: .top) { Hairline() }
        .overlay(alignment: .leading) { if column > 0 { Hairline(vertical: true) } }
    }

    /// Behind the chips, so a click on one never also counts as a click on the day.
    @ViewBuilder
    private var background: some View {
        let base = Rectangle()
            .fill(day == appState.selectedDate ? Theme.selection : .clear)
            .contentShape(Rectangle())
            .onTapGesture {
                // A neighbouring month's day would swap the grid under the pointer.
                if inMonth, day != appState.selectedDate { appState.select(day) } else { appState.escape() }
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded { appState.showDay(day) })
            .accessibilityHidden(true)
        if readOnlyOwner == nil {
            base.contextMenu {
                Button("Add Block Here") { actions.addBlock(on: day) }
                Button("Open Day") { appState.showDay(day) }
            }
        } else {
            base
        }
    }

    private func header(hidden: Int) -> some View {
        let isToday = day == appState.today
        let heading = appState.calendar.headingString(day)
        return HStack(spacing: 4) {
            Button { appState.showDay(day) } label: {
                Text("\(day.day)")
                    .font(.system(size: 14, weight: isToday ? .semibold : .regular, design: .serif))
                    .foregroundStyle(isToday ? Theme.surface : (day < appState.today ? Theme.inkMuted : Theme.ink))
                    .frame(minWidth: 22, minHeight: 22)
                    .background(Circle().fill(isToday ? Theme.nowLine : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(heading)")
            .accessibilityLabel("\(heading)\(isToday ? ", today" : ""), \(entries.count) \(entries.count == 1 ? "entry" : "entries"), open day")
            .accessibilityIdentifier("month.day.\(day.isoString)")
            Spacer(minLength: 0)
            if hidden > 0 {
                Button("+\(hidden) more") { appState.showDay(day) }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.inkMuted)
                    .lineLimit(1)
                    .help("Open \(heading) to see everything")
            }
        }
        .frame(height: MonthLayout.headerHeight - MonthLayout.chipSpacing)
    }

    @ViewBuilder
    private func chip(_ entry: ScheduleEntry) -> some View {
        switch entry {
        case .block(let occ):
            if let owner = readOnlyOwner {
                MonthChip(title: occ.displayTitle, startMinutes: occ.startMinutes, color: occ.category.color,
                          isFilled: true, isSelected: detailID == occ.id)
                    .onTapGesture { detailID = occ.id }
                    .popover(isPresented: detailBinding(occ.id), arrowEdge: popoverEdge) {
                        ReadOnlyBlockPopover(occurrence: occ, owner: owner)
                    }
                    .help("\(occ.displayTitle) · \(TimeFormat.range(occ.startMinutes, occ.endMinutes))")
            } else {
                blockChip(occ)
            }
        case .external(let event):
            MonthChip(title: event.displayTitle, startMinutes: event.isAllDay ? nil : event.startMinutes, color: event.color,
                      isFilled: event.isAllDay, isSelected: detailID == event.id)
                .onTapGesture { detailID = event.id }
                .contextMenu {
                    if !event.isPartner {
                        Button("Open in Calendar") { calendarService.openInCalendar(event) }
                    }
                }
                .popover(isPresented: detailBinding(event.id), arrowEdge: popoverEdge) {
                    ExternalEventPopover(event: event)
                }
                .help(event.isAllDay ? event.displayTitle : "\(event.displayTitle) · \(TimeFormat.range(event.startMinutes, event.endMinutes))")
        }
    }

    private func blockChip(_ occ: EventOccurrence) -> some View {
        MonthChip(title: occ.displayTitle, startMinutes: occ.startMinutes, color: occ.category.color, isFilled: true,
                  isSelected: appState.selectedOccurrenceID == occ.id || appState.editingOccurrenceID == occ.id)
            .onTapGesture { appState.edit(occ) }
            .contextMenu { BlockMenu(occurrence: occ, appState: appState, actions: actions, store: store) }
            .popover(isPresented: Binding(
                get: { appState.editingOccurrenceID == occ.id },
                set: { if !$0, appState.editingOccurrenceID == occ.id { appState.editingOccurrenceID = nil } }),
                     arrowEdge: popoverEdge) {
                BlockEditorView(occurrence: occ, isNew: appState.editingIsNew && appState.editingOccurrenceID == occ.id,
                                weekdays: store.currentWeekdays(for: occ))
            }
            .help("\(occ.displayTitle) · \(TimeFormat.range(occ.startMinutes, occ.endMinutes))")
    }

    private func detailBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { detailID == id }, set: { if !$0, detailID == id { detailID = nil } })
    }
}

/// One line of a day: a tinted chip for blocks and all-day events, a ring and plain text for
/// timed calendar events, so what is mine to move stands out.
private struct MonthChip: View {
    let title: String
    let startMinutes: Int?
    let color: Color
    let isFilled: Bool
    let isSelected: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // The time shows only when the whole title fits beside it; the time is in the tooltip and popover.
        ViewThatFits(in: .horizontal) {
            row(showsTime: true)
            row(showsTime: false)
        }
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: MonthLayout.chipHeight)
        .background(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(isFilled ? color.opacity(scheme == .dark ? 0.34 : 0.19) : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(isSelected ? color : .clear, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(startMinutes.map { "\(title), \(TimeFormat.clock($0))" } ?? "\(title), all day")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("month.entry.\(title)")
    }

    private func row(showsTime: Bool) -> some View {
        HStack(spacing: 5) {
            if isFilled {
                RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3).padding(.vertical, 2)
            } else {
                Circle().strokeBorder(color, lineWidth: 1.5).frame(width: 7, height: 7).padding(.leading, 2)
            }
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
            if showsTime, let startMinutes {
                Text(TimeFormat.clock(startMinutes, compact: true))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.inkMuted)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}
