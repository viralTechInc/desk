import SwiftUI

/// The weekly review sheet: look back at the week that is ending, set up the next one, then
/// have the week checked — open time, what's missing, blocks to add — and talk it through.
struct WeeklyReviewView: View {
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(CalendarService.self) private var calendarService
    @Environment(\.dismiss) private var dismiss
    @State private var model: WeeklyReviewModel?

    var body: some View {
        Group {
            if let model {
                ReviewContent(model: model, onClose: { dismiss() })
            } else {
                Color.clear
            }
        }
        .frame(width: 760, height: 660)
        .background(Theme.surface)
        .onAppear {
            guard model == nil else { return }
            let m = WeeklyReviewModel(store: store, appState: appState, settings: settings, calendarService: calendarService)
            if let step = WeeklyReviewModel.Step(rawValue: appState.reviewStartStep) { m.step = step }
            model = m
            runAutoCheckIfAsked()
        }
        .onChange(of: appState.reviewStartStep) {
            if let step = WeeklyReviewModel.Step(rawValue: appState.reviewStartStep) { model?.step = step }
        }
        .onChange(of: appState.reviewAutoCheck) { runAutoCheckIfAsked() }
    }

    private func runAutoCheckIfAsked() {
        guard appState.reviewAutoCheck, let model else { return }
        appState.reviewAutoCheck = false
        Task { await model.check() }
    }
}

private struct ReviewContent: View {
    @Bindable var model: WeeklyReviewModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            StepBar(step: $model.step)
                .padding(.horizontal, Theme.padding)
                .padding(.bottom, 14)
            Hairline()
            ScrollView(.vertical) {
                Group {
                    switch model.step {
                    case .lookingBack: LookingBackStep(model: model)
                    case .lookingAhead: LookingAheadStep(model: model)
                    case .check: CheckStep(model: model)
                    }
                }
                .padding(Theme.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            Hairline()
            footer
        }
        .accessibilityIdentifier("weeklyReview")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Weekly review")
                    .font(.system(size: 22, weight: .regular, design: .serif))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Close") { onClose() }
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 6) {
                Text("Looking back at \(model.reviewedWeekLabel) · planning \(model.planningWeekLabel)")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
                Button(model.reviewedIsCurrentWeek ? "Review last week instead" : "Review this week instead") { model.toggleReviewedWeek() }
                    .buttonStyle(.plain)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, Theme.padding)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    private var footer: some View {
        HStack {
            if model.canGoBack {
                Button("Back") { model.back() }.buttonStyle(QuietButtonStyle())
            }
            Spacer()
            if model.isLastStep {
                Button("Done") { model.finish(); onClose() }
                    .buttonStyle(FilledButtonStyle())
                    .accessibilityIdentifier("review.done")
            } else {
                Button("Continue") { model.next() }
                    .buttonStyle(FilledButtonStyle())
                    .accessibilityIdentifier("review.continue")
            }
        }
        .padding(.horizontal, Theme.padding)
        .padding(.vertical, 14)
    }
}

/// Three clickable steps with a quiet number before each.
private struct StepBar: View {
    @Binding var step: WeeklyReviewModel.Step

    var body: some View {
        HStack(spacing: 18) {
            ForEach(WeeklyReviewModel.Step.allCases) { s in
                let on = s == step
                let done = s.rawValue < step.rawValue
                Button { step = s } label: {
                    HStack(spacing: 7) {
                        ZStack {
                            Circle().fill(on ? Theme.ink : (done ? Theme.accent : Theme.hairline))
                            if done {
                                Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                            } else {
                                Text("\(s.rawValue + 1)").font(.system(size: 10, weight: .semibold)).foregroundStyle(on ? Theme.surface : Theme.inkMuted)
                            }
                        }
                        .frame(width: 18, height: 18)
                        Text(s.title)
                            .font(Theme.toolbar)
                            .foregroundStyle(on ? Theme.ink : Theme.inkMuted)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
            Spacer()
        }
    }
}

// MARK: - Step 1

private struct LookingBackStep: View {
    @Bindable var model: WeeklyReviewModel

    var body: some View {
        let editor = model.reviewedEditor
        let intentions = editor.intentions.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let total = editor.tasks.trimmedForStorage.count
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "The week as planned")
                if intentions.isEmpty && total == 0 {
                    Text("No intentions or week tasks were written for this week.")
                        .font(Theme.caption).foregroundStyle(Theme.inkFaint)
                }
                ForEach(intentions, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("—").foregroundStyle(Theme.inkFaint)
                        Text(line).font(Theme.body).foregroundStyle(Theme.ink)
                    }
                }
                if total > 0 {
                    Text("\(editor.tasks.doneCount) of \(total) week task\(total == 1 ? "" : "s") done")
                        .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "Energy")
                HStack(spacing: 8) {
                    ForEach(1...5, id: \.self) { level in
                        let on = (model.review.energy ?? 0) >= level
                        Button { model.setEnergy(level) } label: {
                            Circle()
                                .fill(on ? Theme.accent : .clear)
                                .overlay(Circle().strokeBorder(on ? Theme.accent : Theme.inkFaint, lineWidth: 1.5))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Energy \(level) of 5")
                    }
                    Text(energyLabel).font(Theme.caption).foregroundStyle(Theme.inkMuted).padding(.leading, 4)
                }
            }

            ForEach(WeekReview.lookingBack) { q in
                QuestionField(question: q, text: Binding(get: { model.answer(q.id) }, set: { model.setAnswer($0, for: q.id) }))
            }
        }
    }

    private var energyLabel: String {
        switch model.review.energy {
        case 1: "Running on empty"
        case 2: "Low"
        case 3: "Steady"
        case 4: "Good"
        case 5: "Full of it"
        default: "How did the week feel?"
        }
    }
}

// MARK: - Step 2

private struct LookingAheadStep: View {
    @Bindable var model: WeeklyReviewModel

    var body: some View {
        let editor = model.planningEditor
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "Intentions for \(model.planningWeekLabel)")
                ForEach(0..<WeekPageEditor.rows, id: \.self) { i in
                    TextField("", text: Binding(get: { editor.intentions[i] }, set: { editor.setIntention($0, at: i) }),
                              prompt: Text(i == 0 ? "Next week I want to…" : "").foregroundStyle(Theme.inkFaint))
                        .textFieldStyle(.plain)
                        .font(Theme.body)
                        .foregroundStyle(Theme.ink)
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) { Hairline(color: Theme.ruledLine) }
                        .accessibilityLabel("Intention \(i + 1)")
                        .accessibilityIdentifier("review.intention.\(i + 1)")
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    SectionLabel(text: "Must do next week")
                    Spacer()
                    TaskCount(tasks: editor.tasks)
                }
                Text("These land on next week's brain dump, on every day of that week.")
                    .font(Theme.caption).foregroundStyle(Theme.inkFaint)
                TaskListEditor(tasks: Binding(get: { editor.tasks }, set: { editor.tasks = $0 }),
                               idPrefix: "reviewTask", day: model.planningWeekStart)
            }

            ForEach(WeekReview.lookingAhead) { q in
                QuestionField(question: q, text: Binding(get: { model.answer(q.id) }, set: { model.setAnswer($0, for: q.id) }))
            }
        }
    }
}

/// A prompt, its hint and a few lines to answer in.
private struct QuestionField: View {
    let question: WeekReview.Question
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(question.prompt)
                .font(Theme.bodyMedium)
                .foregroundStyle(Theme.ink)
            Text(question.hint)
                .font(Theme.caption)
                .foregroundStyle(Theme.inkFaint)
            TextEditor(text: $text)
                .font(Theme.body)
                .foregroundStyle(Theme.ink)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 72)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.surfaceRaised))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                .accessibilityLabel(question.prompt)
                .accessibilityIdentifier("review.\(question.id)")
        }
    }
}

// MARK: - Step 3

private struct CheckStep: View {
    @Bindable var model: WeeklyReviewModel
    @Environment(AppState.self) private var appState
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let advisor = model.advisor {
                HStack(spacing: 6) {
                    Image(systemName: advisor.isCloud ? "cloud" : "laptopcomputer")
                        .font(.system(size: 11, weight: .semibold))
                    Text(advisor.isCloud
                         ? "Checked by \(advisor.displayName), with your key. Your answers and next week's plan are sent for each reply."
                         : "Checked by \(advisor.displayName). Nothing leaves this Mac.")
                    Spacer(minLength: 8)
                    Button("Change…") { appState.openSettings(tab: "ai") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.accent)
                }
                .font(Theme.caption)
                .foregroundStyle(Theme.inkMuted)

                if model.transcript.isEmpty && !model.isThinking {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Have the coming week looked over: what's planned, where the open time is, what your review says should get time, and what seems missing or too much.")
                            .font(Theme.body)
                            .foregroundStyle(Theme.ink)
                        Button("Check my week") { Task { await model.check() } }
                            .buttonStyle(FilledButtonStyle())
                            .accessibilityIdentifier("review.check")
                    }
                }

                ForEach(model.transcript) { turn in
                    TurnView(turn: turn, model: model)
                }

                if model.isThinking {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Thinking…").font(Theme.caption).foregroundStyle(Theme.inkMuted)
                    }
                }

                if let error = model.errorMessage {
                    Text(error)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.danger)
                        .textSelection(.enabled)
                }

                if !model.transcript.isEmpty {
                    HStack(spacing: 8) {
                        TextField("", text: $model.question, prompt: Text("Ask about the week, or say what to change…").foregroundStyle(Theme.inkFaint))
                            .textFieldStyle(.plain)
                            .font(Theme.body)
                            .foregroundStyle(Theme.ink)
                            .focused($inputFocused)
                            .onSubmit { Task { await model.send() } }
                            .disabled(model.isThinking)
                            .accessibilityIdentifier("review.question")
                        Button("Send") { Task { await model.send() } }
                            .buttonStyle(QuietButtonStyle(prominent: true))
                            .disabled(model.isThinking || model.question.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surfaceRaised))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No AI to check the week with yet")
                        .font(Theme.bodyMedium).foregroundStyle(Theme.ink)
                    Text("Desk can use Apple Intelligence on this Mac (macOS 26, Apple silicon, Apple Intelligence on), where nothing leaves the Mac, or Claude with your own API key. Choose in Settings → AI.")
                        .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                    Button("Open AI Settings") { appState.openSettings(tab: "ai") }
                        .buttonStyle(QuietButtonStyle(prominent: true))
                }
            }
        }
    }
}

private struct TurnView: View {
    let turn: AdvisorTurn
    let model: WeeklyReviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if turn.role == .user {
                Text(turn.text)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.selection))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .textSelection(.enabled)
            } else {
                Text(turn.text)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !turn.suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(turn.suggestions) { s in SuggestionRow(suggestion: s, model: model) }
                    }
                }
            }
        }
    }
}

private struct SuggestionRow: View {
    let suggestion: BlockSuggestion
    let model: WeeklyReviewModel
    @Environment(AppState.self) private var appState

    var body: some View {
        let added = model.isAdded(suggestion)
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(suggestion.category.color)
                .frame(width: 3)
                .padding(.vertical, 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(suggestion.title)
                    .font(Theme.bodyMedium)
                    .foregroundStyle(Theme.ink)
                Text("\(appState.calendar.headingString(suggestion.date)) · \(TimeFormat.range(suggestion.startMinutes, suggestion.endMinutes)) · \(suggestion.category.label)")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
                if !suggestion.reason.isEmpty {
                    Text(suggestion.reason)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button(added ? "Added" : "Add") { model.add(suggestion) }
                .buttonStyle(QuietButtonStyle(prominent: !added))
                .disabled(added)
                .accessibilityLabel(added ? "Added \(suggestion.title)" : "Add \(suggestion.title)")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
