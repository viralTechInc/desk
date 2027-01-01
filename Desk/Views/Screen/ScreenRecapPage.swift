import SwiftUI

/// Screen recap: where a day on the Mac went, what a model made of it, and what could be
/// automated. J / K or the arrows move through the days.
struct ScreenRecapPage: View {
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Environment(ScreenRecorder.self) private var screen
    @State private var confirmDelete = false
    @State private var open: Set<String> = []

    var body: some View {
        let date = appState.selectedDate
        let day = screen.day(date)
        VStack(alignment: .leading, spacing: 0) {
            PageHeader {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("Screen recap")
                        .font(Theme.weekHeading).foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("recapHeading")
                    Text(appState.calendar.nearDayString(date, today: appState.today))
                        .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                    if screen.isOn { ScreenPauseButton() }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if !screen.isOn { intro }
                    if screen.status == .needsPermission { permission }
                    if let day, !day.spans.isEmpty {
                        content(day, ScreenStats(day.spans))
                    } else if screen.isOn {
                        Text(date == appState.today ? "Nothing yet. Keep working; this fills in as you go." : "Nothing was recorded this day.")
                            .font(Theme.body).foregroundStyle(Theme.inkMuted)
                    }
                }
                .padding(Theme.padding)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, Theme.pageBottom)
        }
        .confirmationDialog("Delete this day's screen recap?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { screen.deleteDay(date) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The times, the words and the written recap of this day are removed from this Mac. This can't be undone.")
        }
    }

    // MARK: Before it's on

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("See where your day went, and what could be automated")
                .font(.system(size: 19, design: .serif)).foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 7) {
                point("clock", "Desk notes which app and window is in front, and once a minute reads the words in that window. Pictures are never saved.")
                point("text.append", "In the evening you get a recap: your time, what you worked on, and ideas to automate.")
                point("lock", "It all stays on this Mac, unless you pick a cloud model to write the recap.")
                point("hand.raised", "Pause it any time, and choose apps it never looks at. Password apps are on that list already.")
            }
            HStack(spacing: 8) {
                Button("Turn On") { screen.turnOn() }
                    .buttonStyle(FilledButtonStyle())
                    .disabled(!screen.isAvailable)
                    .accessibilityIdentifier("recap.turnOn")
                Button("Settings…") { appState.openSettings(tab: "screen") }.buttonStyle(QuietButtonStyle())
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.hairline))
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Theme.accent).frame(width: 18)
            Text(text).font(.system(size: 13.5)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Desk can only see which app is in front").font(Theme.bodyMedium).foregroundStyle(Theme.ink)
            Text("To see windows and read them, turn on Desk under Screen & System Audio Recording, then reopen Desk. macOS applies the switch only when Desk starts.")
                .font(Theme.caption).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Open Settings") { RecordingPermissions.openSystemAudioSettings() }.buttonStyle(QuietButtonStyle(prominent: true))
                Button("Reopen Desk") { RecordingPermissions.reopenDesk() }.buttonStyle(QuietButtonStyle())
            }
        }
    }

    // MARK: A day

    @ViewBuilder private func content(_ day: ScreenDay, _ stats: ScreenStats) -> some View {
        let colors = ScreenColors(stats)
        HStack(alignment: .top, spacing: 36) {
            figure(ScreenStats.time(stats.total), "at the Mac")
            if let longest = stats.longest { figure(ScreenStats.time(longest.seconds), "longest stretch, in \(longest.app ?? "")") }
            figure("\(stats.switches)", "app switches")
        }
        ScreenStrip(stats: stats, colors: colors, calendar: appState.calendar)
        recap(day)
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Where the time went")
            ForEach(stats.apps.prefix(12)) { app in appRow(app, of: stats, color: colors[app.name]) }
            if stats.privateTime > 0 {
                Text("\(ScreenStats.time(stats.privateTime)) in private apps and windows. Nothing else was noted about it.")
                    .font(Theme.caption).foregroundStyle(Theme.inkMuted)
            }
        }
        if !stats.bounces.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "Back and forth")
                ForEach(stats.bounces.prefix(5), id: \.self) { b in
                    Text("\(b.first) and \(b.second), \(b.times) times").font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                }
            }
        }
        Button("Delete This Day…") { confirmDelete = true }.buttonStyle(QuietButtonStyle())
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 24, design: .serif)).foregroundStyle(Theme.ink)
            Text(label).font(Theme.caption).foregroundStyle(Theme.inkMuted)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func recap(_ day: ScreenDay) -> some View {
        let isWriting = screen.writing == day.date
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SectionLabel(text: "Recap")
                Spacer(minLength: 0)
                if isWriting {
                    ProgressView().controlSize(.small)
                    Text("Writing…").font(Theme.caption).foregroundStyle(Theme.inkMuted)
                } else if day.hasDetails {
                    Button(day.recap == nil ? "Write It Now" : "Write Again") { screen.writeRecap(for: day.date) }
                        .buttonStyle(QuietButtonStyle(prominent: day.recap == nil))
                        .disabled(screen.writing != nil)
                        .accessibilityIdentifier("recap.write")
                }
            }
            if let problem = screen.problems[day.date] {
                HStack(spacing: 8) {
                    Text(problem).font(Theme.caption).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
                    Button("Settings…") { appState.openSettings(tab: "screen") }.buttonStyle(QuietButtonStyle())
                }
            }
            if let recap = day.recap {
                Text(recap.summary).font(Theme.body).foregroundStyle(Theme.ink).lineSpacing(3)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("Written by \(recap.model) at \(recap.writtenAt.formatted(date: .omitted, time: .shortened))\(recap.isLocal ? "" : ", which was sent this day's log")")
                    .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                SectionLabel(text: "Could be automated").padding(.top, 12)
                if recap.ideas.isEmpty {
                    Text("Nothing stood out this day.").font(.system(size: 13.5)).foregroundStyle(Theme.inkMuted)
                }
                ForEach(recap.ideas) { idea in ideaRow(idea, day.date) }
            } else if !isWriting, screen.problems[day.date] == nil {
                Text(waiting(day)).font(.system(size: 13.5)).foregroundStyle(Theme.inkMuted)
            }
        }
    }

    private func waiting(_ day: ScreenDay) -> String {
        if day.date == appState.today, screen.isOn, appState.calendar.minutesFromMidnight(Date()) < screen.recapMinutes {
            return "It's written at \(TimeFormat.clock(screen.recapMinutes)), or whenever you ask."
        }
        return "No recap was written for this day."
    }

    private func ideaRow(_ idea: AutomationIdea, _ date: LocalDate) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(idea.title).font(Theme.bodyMedium).foregroundStyle(Theme.ink)
                if !idea.why.isEmpty { Text(idea.why).font(.system(size: 13)).foregroundStyle(Theme.inkMuted) }
                if !idea.how.isEmpty { Text(idea.how).font(.system(size: 13.5)).foregroundStyle(Theme.ink) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            Spacer(minLength: 8)
            if idea.isAdded {
                Label("In to-dos", systemImage: "checkmark").font(Theme.caption).foregroundStyle(Theme.inkMuted)
            } else {
                Button("Add to To-dos") {
                    var task = TaskItem(text: idea.title)
                    task.notes = [idea.why, idea.how].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    store.editTasks(in: .day(appState.today)) { $0.append(task) }
                    screen.markAdded(idea.id, on: date)
                }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .help("Adds it to today's list")
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.hairline))
    }

    private func appRow(_ app: ScreenStats.AppUse, of stats: ScreenStats, color: Color) -> some View {
        let isOpen = open.contains(app.name)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if isOpen { open.remove(app.name) } else { open.insert(app.name) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .foregroundStyle(Theme.inkFaint).opacity(app.windows.isEmpty ? 0 : 1)
                    Text(app.name).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                        .frame(width: 170, alignment: .leading)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3).fill(color)
                            .frame(width: max(3, geo.size.width * app.seconds / max(stats.apps.first?.seconds ?? 1, 1)))
                    }
                    .frame(height: 10)
                    Text(ScreenStats.time(app.seconds)).font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.inkMuted)
                        .frame(width: 90, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(app.windows.isEmpty)
            if isOpen {
                ForEach(app.windows.prefix(10)) { window in
                    HStack {
                        Text(window.title).lineLimit(1)
                        Spacer(minLength: 12)
                        Text("\(ScreenStats.time(window.seconds))\(window.visits > 1 ? ", \(window.visits) visits" : "")").monospacedDigit()
                    }
                    .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                    .padding(.leading, 20)
                }
            }
        }
    }
}

/// The day's biggest apps each get a colour; the rest share a quiet one.
struct ScreenColors {
    private var byApp: [String: Color] = [:]
    let named: [String]

    init(_ stats: ScreenStats) {
        named = stats.apps.prefix(5).map(\.name)
        for (i, name) in named.enumerated() { byApp[name] = Theme.accountColor(i) }
    }

    subscript(app: String?) -> Color { app.flatMap { byApp[$0] } ?? Theme.inkFaint }
}

/// The day as one strip, coloured by app, with the hours under it and the apps named below.
private struct ScreenStrip: View {
    let stats: ScreenStats
    let colors: ScreenColors
    let calendar: DeskCalendar

    var body: some View {
        if let first = stats.runs.first, let last = stats.runs.last {
            let from = calendar.minutesFromMidnight(first.start) / 60 * 60
            // A day that ends at midnight reads as minute 0 of the next one.
            let lastMinute = calendar.localDate(from: last.end) == calendar.localDate(from: first.start) ? calendar.minutesFromMidnight(last.end) : 24 * 60
            let to = max(from + 60, (lastMinute + 59) / 60 * 60)
            VStack(alignment: .leading, spacing: 8) {
                Canvas { context, size in
                    let scale = size.width / Double(to - from)
                    for run in stats.runs {
                        let x = (Double(calendar.minutesFromMidnight(run.start)) - Double(from)) * scale
                        let width = max(1, run.seconds / 60 * scale)
                        context.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)),
                                     with: .color(run.app == nil ? Theme.hairlineStrong : colors[run.app]))
                    }
                }
                .frame(height: 30)
                .background(Theme.hairline.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .accessibilityLabel("The day hour by hour, coloured by app")
                HStack {
                    Text(TimeFormat.clock(from, compact: true))
                    Spacer()
                    Text(TimeFormat.clock((from + to) / 2, compact: true))
                    Spacer()
                    Text(TimeFormat.clock(to, compact: true))
                }
                .font(Theme.gutter).foregroundStyle(Theme.inkMuted)
                FlowLayout(spacing: 12) {
                    ForEach(colors.named, id: \.self) { name in legend(name, colors[name]) }
                    if stats.apps.count > colors.named.count { legend("Other apps", Theme.inkFaint) }
                }
            }
        }
    }

    private func legend(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(name).font(Theme.caption).foregroundStyle(Theme.inkMuted)
        }
    }
}

// MARK: Pausing, from anywhere

/// Resume, or a menu of how long to pause for.
struct ScreenPauseButton: View {
    @Environment(ScreenRecorder.self) private var screen

    var body: some View {
        if screen.status == .paused {
            Button { screen.resume() } label: { Label("Resume", systemImage: "play.fill") }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .accessibilityIdentifier("recap.resume")
        } else {
            Menu {
                ScreenPauseChoices()
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("recap.pause")
        }
    }
}

private struct ScreenPauseChoices: View {
    @Environment(ScreenRecorder.self) private var screen

    var body: some View {
        Button("For an Hour") { screen.pauseForAnHour() }
        Button("Until Tomorrow") { screen.pauseUntilTomorrow() }
        Button("Until I Resume") { screen.pause(until: nil) }
    }
}

/// In the footer of every page while the recap is on, so it's never recording unnoticed.
struct ScreenFooterControl: View {
    @Environment(ScreenRecorder.self) private var screen

    var body: some View {
        if screen.isOn {
            let paused = screen.status == .paused
            Button { paused ? screen.resume() : screen.pause(until: nil) } label: {
                Image(systemName: paused ? "eye.slash" : "eye")
            }
            .buttonStyle(IconButtonStyle())
            .help(paused ? "The screen recap is paused. Click to resume." : "The screen recap is noting what's on screen. Click to pause.")
            .accessibilityLabel(paused ? "Resume the screen recap" : "Pause the screen recap")
            .accessibilityIdentifier("toolbar.screenRecap")
        }
    }
}

/// The same in the menu bar, for when Desk is behind other windows.
struct ScreenMenuBarRow: View {
    @Environment(ScreenRecorder.self) private var screen

    var body: some View {
        if screen.isOn {
            HStack {
                Label(screen.status == .paused ? "Screen recap paused" : "Screen recap on", systemImage: screen.status == .paused ? "eye.slash" : "eye")
                    .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                Spacer()
                ScreenPauseButton()
            }
        }
    }
}

#if DEBUG
extension ScreenDay {
    /// A made-up day for screenshots.
    static func sample(on date: LocalDate, calendar: DeskCalendar) -> ScreenDay {
        var spans: [ScreenSpan] = []
        var minute = 8 * 60 + 40
        func add(_ app: String?, _ title: String?, _ minutes: Int) {
            spans.append(ScreenSpan(start: calendar.date(date, minutesFromMidnight: minute), end: calendar.date(date, minutesFromMidnight: minute + minutes),
                                    app: app, bundleID: app.map { "com.example.\($0)" }, title: title, text: title))
            minute += minutes
        }
        add("Mail", "Inbox", 22)
        add("Xcode", "CheckoutView.swift", 64)
        for order in 1...7 {
            add("Safari", "Orders, Northwind admin", 4)
            add("Numbers", "Weekly orders", 3)
            if order == 4 { add("Messages", "Priya", 6) }
        }
        minute += 48
        add("Figma", "Landing page v3", 71)
        add(nil, nil, 9)
        add("Xcode", "CheckoutView.swift", 83)
        add("Safari", "Pull request 42", 18)
        add("Mail", "Re: Invoice for December", 16)
        add("Slack", "#launch", 24)
        let covered = ScreenStats(spans).total
        return ScreenDay(date: date, spans: spans, recap: DayRecap(
            summary: "Most of your day went to the checkout screen in Xcode, in two long stretches before and after lunch. In between you worked on the landing page in Figma. The late morning was broken up by moving order numbers from the Northwind admin into a spreadsheet, one at a time.",
            ideas: [
                AutomationIdea(title: "Fill the weekly orders sheet by itself", why: "You went between the Northwind admin and Numbers 13 times in under an hour.",
                               how: "Export the orders as a CSV on a schedule and import it into the sheet, or have a script read them from the admin's API."),
                AutomationIdea(title: "Draft invoice replies from a template", why: "You wrote several short replies about December invoices in Mail.",
                               how: "Save the reply as a text shortcut, or ask the chat to draft it from the email."),
            ],
            writtenAt: calendar.date(date, minutesFromMidnight: 18 * 60), model: "Apple Intelligence on this Mac", isLocal: true, covered: covered))
    }
}
#endif
