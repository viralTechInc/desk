import SwiftUI

/// Suggestions: what Desk thinks was missed, each with a Yes and a No, and everything about the
/// checking in one place: what it reads, which model does it, and when.
struct NudgesPage: View {
    @Environment(NudgeCenter.self) private var center
    @Environment(AppState.self) private var appState
    @Environment(MailStore.self) private var mail
    @Environment(ScreenRecorder.self) private var screen
    @Environment(CalendarService.self) private var calendars
    @State private var cloudPick: ProviderConfig?
    @State private var showsSent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(showsNavigation: false) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("Suggestions")
                        .font(Theme.weekHeading).foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("nudgesHeading")
                    if center.isOn { status }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if center.isOn { waiting } else { intro }
                    reads
                    model
                    if center.isOn {
                        when
                        sent
                        answers
                        Button("Turn Off") { center.turnOff() }.buttonStyle(QuietButtonStyle(prominent: true))
                            .accessibilityIdentifier("nudges.turnOff")
                    }
                }
                .padding(Theme.padding)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, Theme.pageBottom)
        }
        .alert("Let \(cloudPick?.name ?? "") read this?", isPresented: Binding(get: { cloudPick != nil }, set: { if !$0 { cloudPick = nil } }),
               presenting: cloudPick) { config in
            Button("Use \(config.name)") { center.choose(.provider(config.id)) }
            Button("Cancel", role: .cancel) {}
        } message: { config in
            Text("\(config.name) doesn't run on this Mac. At each check where something changed, it's sent what's ticked here: \(tickedNames). Your screen recap is left out unless \(config.name) is also the model picked in Settings → Screen. Checks use your \(config.name) account, so they may cost money.")
        }
    }

    // MARK: Top

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Desk looks around for you, and asks")
                .font(.system(size: 19, design: .serif)).foregroundStyle(Theme.ink)
            Text("Every so often a model reads what you tick below and looks for what you may have missed, like an email waiting for an answer or a deadline with no time set aside. It asks one thing at a time. Yes does it, No drops it, and nothing happens without a Yes.")
                .font(.system(size: 13.5)).foregroundStyle(Theme.ink).lineSpacing(2)
            Button("Turn On") { center.turnOn() }
                .buttonStyle(FilledButtonStyle())
                .disabled(!center.isAvailable || center.sources.isEmpty || !hasModel)
                .accessibilityIdentifier("nudges.turnOn")
                .padding(.top, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.hairline))
    }

    private var status: some View {
        HStack(spacing: 8) {
            if center.isChecking {
                ProgressView().controlSize(.small)
                Text("Checking…")
            } else {
                if let last = center.lastCheck {
                    Text("Last checked \(last.at.formatted(date: Calendar.current.isDateInToday(last.at) ? .omitted : .abbreviated, time: .shortened))")
                }
                Button("Check Now") { center.check(asked: true) }
                    .buttonStyle(QuietButtonStyle(prominent: true))
                    .accessibilityIdentifier("nudges.check")
            }
        }
        .font(Theme.caption).foregroundStyle(Theme.inkMuted)
    }

    @ViewBuilder private var waiting: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let problem = center.problem {
                Text(problem).font(Theme.caption).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if let outcome = center.outcome { NudgeOutcomeRow(outcome: outcome) }
            if center.waiting.isEmpty {
                Text("Nothing to ask you right now.").font(Theme.body).foregroundStyle(Theme.inkMuted)
            }
            ForEach(center.waiting) { nudge in
                NudgeRow(nudge: nudge)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.surfaceRaised))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.hairline))
            }
        }
    }

    // MARK: What it reads

    private var reads: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "What it reads")
            ForEach(NudgeSource.allCases) { source in
                Toggle(isOn: Binding(get: { center.sources.contains(source) }, set: { center.setReads(source, $0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name(source)).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                        Text(detail(source)).font(Theme.caption).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 4)
                }
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("nudges.reads.\(source.rawValue)")
            }
        }
    }

    private func name(_ source: NudgeSource) -> String {
        switch source {
        case .calendar: "Calendar"
        case .todos: "To-dos"
        case .mail: "Mail"
        case .memory: "Memory"
        case .recap: "Screen recap"
        }
    }

    private var tickedNames: String {
        NudgeSource.allCases.filter(center.sources.contains).map { name($0).lowercased() }.formatted(.list(type: .and))
    }

    private func detail(_ source: NudgeSource) -> String {
        // The on-device model is too small for the rest.
        if case .success(let found) = center.resolveModel(), !found.model.reads.contains(source) {
            switch source {
            case .todos: return "Desk itself looks for ones due within two days that have no day set."
            case .recap: return "Desk offers the recap's ideas to automate, as written."
            case .calendar, .memory: return "Not read by Apple Intelligence on this Mac, which only spots emails waiting for an answer. Another model reads this too."
            case .mail: break
            }
        }
        switch source {
        case .calendar: return "The next 7 days: titles, times and places" + (calendars.isAvailable ? ", from Desk and the calendars you show in it." : " of what's in Desk.")
        case .todos: return "Open to-dos from every list and project, with their dates. Not their notes."
        case .mail: return mail.hasAccounts ? "Unread messages: who from, subject and first line. Not the full text." : "No mail account is connected yet."
        case .memory: return "The facts on the Memory page that fit what's going on."
        case .recap:
            if case .success(let found) = center.resolveModel(), !found.model.isLocal, !center.readable(by: found).contains(.recap) {
                return "Not read: \(found.model.name) is a cloud model, and it isn't the one you picked for your recap in Settings → Screen."
            }
            return "The written recap of today and yesterday, and its ideas to automate. Not window titles or words on screen."
        }
    }

    // MARK: Which model

    private var hasModel: Bool {
        if case .success = center.resolveModel() { return true }
        return false
    }

    private var model: some View {
        let providers = center.providers()
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Who does the reading")
            Picker("Model", selection: Binding(get: { center.modelChoice }, set: { pick($0, providers) })) {
                Text("A model on this Mac (automatic)").tag(NudgeCenter.ModelChoice.automatic)
                Text("Apple Intelligence").tag(NudgeCenter.ModelChoice.apple)
                ForEach(providers) { config in
                    Text(center.makeProvider(config).info.isLocal ? config.name : "\(config.name) (cloud)").tag(NudgeCenter.ModelChoice.provider(config.id))
                }
            }
            .labelsHidden().fixedSize()
            .accessibilityIdentifier("nudges.model")
            switch center.resolveModel() {
            case .success(let found):
                note(found.model.isLocal ? "\(found.model.name) reads it. Nothing leaves your own machines."
                     : "What's ticked is sent to \(found.model.name) at each check where something changed.")
            case .failure(let problem):
                Text(problem.message).font(Theme.caption).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            note("Models are added on the Chat page.")
        }
    }

    /// A cloud model is only chosen after saying what it will be sent.
    private func pick(_ choice: NudgeCenter.ModelChoice, _ providers: [ProviderConfig]) {
        if case .provider(let id) = choice, let config = providers.first(where: { $0.id == id }), !center.makeProvider(config).info.isLocal {
            cloudPick = config
        } else {
            center.choose(choice)
        }
    }

    // MARK: When

    private var when: some View {
        @Bindable var center = center
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "When")
            HStack(spacing: 8) {
                Picker("Check", selection: $center.every) {
                    Text("every 15 minutes").tag(15)
                    Text("every 30 minutes").tag(30)
                    Text("every hour").tag(60)
                    Text("every 3 hours").tag(180)
                }
                .fixedSize()
                Picker("from", selection: $center.from) {
                    ForEach(Array(stride(from: 0, through: center.until - 60, by: 60)), id: \.self) { Text(TimeFormat.clock($0)).tag($0) }
                }
                .fixedSize()
                Picker("to", selection: $center.until) {
                    ForEach(Array(stride(from: center.from + 60, through: 24 * 60, by: 60)), id: \.self) { Text(TimeFormat.clock($0)).tag($0) }
                }
                .fixedSize()
            }
            .font(.system(size: 13.5))
            Toggle("Ask in a notification when Desk is behind other windows", isOn: $center.notifies)
                .toggleStyle(.checkbox).font(.system(size: 13.5))
                .onChange(of: center.notifies) { if center.notifies { center.askToNotify() } }
            note("It works while Desk is open, and waits once \(NudgeCenter.mostWaiting) suggestions are unanswered.")
        }
    }

    @ViewBuilder private var sent: some View {
        if let text = center.lastSent {
            VStack(alignment: .leading, spacing: 8) {
                Button(showsSent ? "Hide What It Read" : "Show What It Read") { showsSent.toggle() }
                    .buttonStyle(QuietButtonStyle(prominent: true))
                if showsSent {
                    Text(text).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.ink)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.surfaceRaised))
                }
            }
        }
    }

    @ViewBuilder private var answers: some View {
        if !center.answered.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "Your answers")
                ForEach(center.answered.prefix(15)) { nudge in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(nudge.answer == .yes ? "Yes" : "No").font(Theme.caption.weight(.semibold))
                            .foregroundStyle(nudge.answer == .yes ? Theme.accent : Theme.inkMuted).frame(width: 26, alignment: .leading)
                        Text(nudge.action.text).font(.system(size: 13.5)).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer(minLength: 8)
                        if let at = nudge.answeredAt {
                            Text(at.formatted(date: .abbreviated, time: .shortened)).font(Theme.caption).foregroundStyle(Theme.inkMuted)
                        }
                    }
                }
                Button("Forget These") { center.forgetAnswers() }.buttonStyle(QuietButtonStyle())
                    .help("Desk may then ask the same things again")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.caption).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Asking, anywhere

/// One question with its reason, and Yes and No.
struct NudgeRow: View {
    @Environment(NudgeCenter.self) private var center
    @Environment(AppState.self) private var appState
    let nudge: Nudge
    var lines: Int?

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(center.question(nudge)).font(Theme.bodyMedium).foregroundStyle(Theme.ink).lineLimit(lines)
                if !nudge.why.isEmpty {
                    Text(nudge.why).font(.system(size: 13)).foregroundStyle(Theme.inkMuted).lineLimit(lines)
                }
                if let mail = nudge.action.mail {
                    Button("From “\(mail.subject)”") { appState.showInbox(selecting: MessageKey(account: mail.account, id: mail.id)) }
                        .buttonStyle(.plain).font(Theme.caption).foregroundStyle(Theme.accent).lineLimit(1)
                        .help("Open the email")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("No") { center.answer(nudge.id, yes: false) }
                    .buttonStyle(QuietButtonStyle(prominent: true))
                    .accessibilityIdentifier("nudge.no")
                Button("Yes") { center.answer(nudge.id, yes: true) }
                    .buttonStyle(FilledButtonStyle())
                    .accessibilityIdentifier("nudge.yes")
            }
            .fixedSize()
        }
    }
}

/// What the last answer did, for a moment, with Undo.
struct NudgeOutcomeRow: View {
    @Environment(NudgeCenter.self) private var center
    let outcome: NudgeCenter.Outcome

    var body: some View {
        HStack(spacing: 8) {
            Text(outcome.message).font(.system(size: 13.5)).foregroundStyle(Theme.ink)
            if outcome.undo != nil {
                Button("Undo") { center.undoLast() }.buttonStyle(QuietButtonStyle(prominent: true))
            }
            Spacer(minLength: 0)
        }
    }
}

/// Between any page and the footer while there is something to ask. It takes its own room, so
/// it never covers the page.
struct NudgeStrip: View {
    @Environment(NudgeCenter.self) private var center

    var body: some View {
        if let outcome = center.outcome {
            strip { NudgeOutcomeRow(outcome: outcome) }
        } else if let nudge = center.current {
            strip { NudgeRow(nudge: nudge, lines: 2) }
                .accessibilityIdentifier("nudgeStrip")
        }
    }

    private func strip(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "lightbulb").font(.system(size: 14)).foregroundStyle(Theme.accent)
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.selection))
        .padding(.horizontal, Theme.margin)
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
    }
}

/// The same question in the menu bar, for when Desk is behind other windows.
struct NudgeMenuBarRow: View {
    @Environment(NudgeCenter.self) private var center

    var body: some View {
        if let outcome = center.outcome {
            NudgeOutcomeRow(outcome: outcome)
        } else if let nudge = center.current {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "Suggestion")
                Text(center.question(nudge)).font(Theme.bodyMedium).foregroundStyle(Theme.ink)
                if !nudge.why.isEmpty { Text(nudge.why).font(Theme.caption).foregroundStyle(Theme.inkMuted) }
                HStack(spacing: 8) {
                    Button("Yes") { center.answer(nudge.id, yes: true) }.buttonStyle(FilledButtonStyle())
                    Button("No") { center.answer(nudge.id, yes: false) }.buttonStyle(QuietButtonStyle(prominent: true))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#if DEBUG
extension NudgeCenter {
    /// Made-up suggestions for screenshots; the to-do to plan is really added, so Yes works.
    func debugSeedSamples() {
        let store = desk.store, calendar = store.calendar, now = Date()
        let today = calendar.today(now: now), tomorrow = calendar.adding(days: 1, to: today)
        let quote = TaskItem(text: "Send the Northwind quote")
        store.addTask(quote, to: .week(calendar.startOfWeek(containing: today)))
        let all = Set(NudgeSource.allCases)
        var old = Nudge(action: .todo(text: "Renew the example.com domain", day: today, mail: nil, idea: nil), why: "", createdAt: now.addingTimeInterval(-90_000), sources: all)
        old.answer = .yes
        old.answeredAt = now.addingTimeInterval(-86_400)
        var refused = Nudge(action: .event(title: "Webinar on pricing", day: today, start: 600, end: 660), why: "", createdAt: now.addingTimeInterval(-95_000), sources: all)
        refused.answer = .no
        refused.answeredAt = now.addingTimeInterval(-90_000)
        debugSeed([
            old, refused,
            Nudge(action: .todo(text: "Reply to Priya about the launch date", day: today,
                                mail: TaskMailLink(account: "sam@example.com", id: "sample", subject: "Launch date?"), idea: nil),
                  why: "Priya asked yesterday which day you're launching and hasn't had an answer.", createdAt: now, sources: all),
            Nudge(action: .plan(task: quote.id, text: quote.text, day: tomorrow),
                  why: "It's due this week and no day is set for it.", createdAt: now, sources: all),
            Nudge(action: .event(title: "Call with the Northwind team", day: tomorrow, start: 14 * 60, end: 14 * 60 + 30),
                  why: "Their email confirms tomorrow at 14:00, and your calendar is free then.", createdAt: now, sources: all),
        ], check: NudgeCheck(at: now, model: "Apple Intelligence on this Mac", isLocal: true, sources: all, fingerprint: ""))
    }
}
#endif
