import Foundation
import Observation

/// State behind the weekly review sheet: which two weeks it is about, the answers (written
/// through to the reviewed week's page), the planning week's editor, and the conversation
/// with the advisor. Lives only while the sheet is open.
@MainActor
@Observable
final class WeeklyReviewModel {
    enum Step: Int, CaseIterable, Identifiable {
        case lookingBack, lookingAhead, check
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .lookingBack: "Looking back"
            case .lookingAhead: "Looking ahead"
            case .check: "Check the week"
            }
        }
    }

    private let store: PlannerStore
    private let appState: AppState
    private let settings: AppSettings
    private let calendarService: CalendarService

    var step: Step = .lookingBack
    /// The week being looked back on; the planning week is the one after it.
    private(set) var reviewedWeekStart: LocalDate
    private(set) var review: WeekReview
    private(set) var transcript: [AdvisorTurn] = []
    private(set) var isThinking = false
    private(set) var errorMessage: String?
    private(set) var addedSuggestionIDs: Set<UUID> = []
    var question = ""

    init(store: PlannerStore, appState: AppState, settings: AppSettings, calendarService: CalendarService) {
        self.store = store
        self.appState = appState
        self.settings = settings
        self.calendarService = calendarService
        let today = appState.today
        let thisWeek = appState.calendar.startOfWeek(containing: today)
        // In the first days of a week the natural review is of the week just finished.
        let dayIndex = appState.calendar.weekDays(containing: today).firstIndex(of: today) ?? 0
        let start = dayIndex < WeekPlanner.freshWeekDays ? appState.calendar.adding(weeks: -1, to: thisWeek) : thisWeek
        reviewedWeekStart = start
        review = store.weekReview(for: start) ?? WeekReview(updatedAt: store.now())
    }

    var calendar: DeskCalendar { appState.calendar }
    var planningWeekStart: LocalDate { calendar.adding(weeks: 1, to: reviewedWeekStart) }
    var reviewedWeekLabel: String { calendar.weekRangeString(containing: reviewedWeekStart) }
    var planningWeekLabel: String { calendar.weekRangeString(containing: planningWeekStart) }
    var reviewedIsCurrentWeek: Bool { reviewedWeekStart == calendar.startOfWeek(containing: appState.today) }

    /// Reviewed week editor (read-only on screen) and the planning week's editor (edited).
    var reviewedEditor: WeekPageEditor { store.weekEditor(for: reviewedWeekStart) }
    var planningEditor: WeekPageEditor { store.weekEditor(for: planningWeekStart) }

    /// Switches between reviewing the current week and the one before it.
    func toggleReviewedWeek() {
        let thisWeek = calendar.startOfWeek(containing: appState.today)
        reviewedWeekStart = reviewedIsCurrentWeek ? calendar.adding(weeks: -1, to: thisWeek) : thisWeek
        review = store.weekReview(for: reviewedWeekStart) ?? WeekReview(updatedAt: store.now())
        transcript.removeAll()
        errorMessage = nil
        addedSuggestionIDs.removeAll()
    }

    // MARK: Answers

    func answer(_ id: String) -> String { review.answer(id) }

    func setAnswer(_ text: String, for id: String) {
        guard review.answer(id) != text else { return }
        review.setAnswer(text, for: id, now: store.now())
        store.setWeekReview(review, for: reviewedWeekStart)
    }

    func setEnergy(_ value: Int?) {
        review.energy = review.energy == value ? nil : value
        review.updatedAt = store.now()
        store.setWeekReview(review, for: reviewedWeekStart)
    }

    /// Done: marks the review complete and saves everything.
    func finish() {
        review.completedAt = store.now()
        store.setWeekReview(review, for: reviewedWeekStart)
        store.flush()
    }

    // MARK: Steps

    var canGoBack: Bool { step != .lookingBack }
    var isLastStep: Bool { step == .check }

    func back() { if let s = Step(rawValue: step.rawValue - 1) { step = s } }
    func next() { if let s = Step(rawValue: step.rawValue + 1) { step = s } }

    // MARK: Advisor

    var advisor: (any WeekAdvisor)? { settings.makeAdvisor() }

    func context() -> WeekPlanContext {
        let days = calendar.weekDays(containing: planningWeekStart)
        let range = days[0]...days[6]
        let blocks = store.occurrences(in: range)
        let events = calendarService.events(in: range, calendar: calendar).filter { !$0.isAllDay }
        let visible = MinuteSpan(start: settings.startHour * 60, end: settings.endHour * 60)
        let reviewed = reviewedEditor
        let planning = planningEditor
        return WeekPlanContext(
            today: appState.today,
            reviewedWeekLabel: reviewedWeekLabel,
            planningWeekLabel: planningWeekLabel,
            review: review,
            reviewedIntentions: reviewed.intentions,
            reviewedTasksDone: reviewed.tasks.doneCount,
            reviewedTasksOpen: reviewed.tasks.filter { !$0.isDone && !$0.isBlankText }.map(\.text),
            planningIntentions: planning.intentions,
            planningTasks: planning.tasks.filter { !$0.isDone && !$0.isBlankText }.map(\.text),
            days: days.map { day in
                var entries: [WeekPlanContext.Entry] = []
                var busy: [MinuteSpan] = []
                for occ in blocks where occ.date == day {
                    entries.append(.init(title: occ.displayTitle, startMinutes: occ.startMinutes, endMinutes: occ.endMinutes, kind: "block", category: occ.category))
                    busy.append(MinuteSpan(start: occ.startMinutes, end: occ.endMinutes))
                }
                for ev in events where ev.date == day {
                    entries.append(.init(title: ev.displayTitle, startMinutes: ev.startMinutes, endMinutes: ev.endMinutes, kind: "meeting", category: nil))
                    if ev.isBusy { busy.append(MinuteSpan(start: ev.startMinutes, end: ev.endMinutes)) }
                }
                entries.sort { $0.startMinutes < $1.startMinutes }
                return WeekPlanContext.Day(
                    date: day, weekdayName: calendar.weekday(of: day).shortName, entries: entries,
                    freeSlots: WeekPlanner.freeSlots(busy: busy, from: visible.start, to: visible.end))
            },
            visibleStartMinutes: visible.start,
            visibleEndMinutes: visible.end)
    }

    /// The first look at the week (no question yet).
    func check() async {
        await ask(nil)
    }

    /// Sends the typed question.
    func send() async {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        question = ""
        await ask(text)
    }

    private func ask(_ text: String?) async {
        guard let advisor else { errorMessage = AdvisorError.unavailable.localizedDescription; return }
        guard !isThinking else { return }
        if let text { transcript.append(AdvisorTurn(role: .user, text: text)) }
        isThinking = true
        errorMessage = nil
        defer { isThinking = false }
        store.flush()
        do {
            let advice = try await advisor.advise(context: context(), transcript: transcript)
            transcript.append(AdvisorTurn(role: .assistant, text: advice.message, suggestions: advice.suggestions))
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
            if text != nil, transcript.last?.role == .user { transcript.removeLast() }
        }
    }

    func add(_ suggestion: BlockSuggestion) {
        guard !addedSuggestionIDs.contains(suggestion.id) else { return }
        if store.createBlock(suggestion.draft, undoName: "Add Suggested Block") != nil {
            addedSuggestionIDs.insert(suggestion.id)
        }
    }

    func isAdded(_ suggestion: BlockSuggestion) -> Bool { addedSuggestionIDs.contains(suggestion.id) }
}
