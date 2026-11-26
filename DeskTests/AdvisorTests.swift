import Testing
import Foundation
@testable import Desk

@Suite("Week planning helpers")
struct WeekPlannerTests {
    @Test func freeSlotsMergeBusySpansAndRespectTheMinimum() {
        let slots = WeekPlanner.freeSlots(
            busy: [MinuteSpan(start: 540, end: 600), MinuteSpan(start: 570, end: 660), MinuteSpan(start: 720, end: 750)],
            from: 480, to: 1080, minimum: 45)
        #expect(slots == [MinuteSpan(start: 480, end: 540), MinuteSpan(start: 660, end: 720), MinuteSpan(start: 750, end: 1080)])
        // A busy span before the window and one after it change nothing; a short gap is skipped.
        let edges = WeekPlanner.freeSlots(busy: [MinuteSpan(start: 0, end: 480), MinuteSpan(start: 510, end: 1200)], from: 480, to: 1080)
        #expect(edges.isEmpty)
        #expect(WeekPlanner.freeSlots(busy: [], from: 480, to: 600) == [MinuteSpan(start: 480, end: 600)])
    }

    @Test func timesParseInSeveralSpellings() {
        #expect(WeekPlanner.minutes(from: "09:30") == 570)
        #expect(WeekPlanner.minutes(from: "9:30") == 570)
        #expect(WeekPlanner.minutes(from: "9") == 540)
        #expect(WeekPlanner.minutes(from: "14h") == 840)
        #expect(WeekPlanner.minutes(from: "9h15") == 555)
        #expect(WeekPlanner.minutes(from: "24:00") == 1440)
        #expect(WeekPlanner.minutes(from: "25:00") == nil)
        #expect(WeekPlanner.minutes(from: "9:75") == nil)
        #expect(WeekPlanner.minutes(from: "noon") == nil)
    }

    @Test func suggestionsMayNestInsideABlockButNeverCrossOne() {
        let entries: [WeekPlanContext.Entry] = [
            .init(title: "Work", startMinutes: 540, endMinutes: 1020, kind: "block", category: .work),
            .init(title: "Client call", startMinutes: 600, endMinutes: 660, kind: "block", category: .work),
            .init(title: "Standup", startMinutes: 1080, endMinutes: 1110, kind: "meeting", category: nil),
        ]
        #expect(WeekPlanner.fits(MinuteSpan(start: 660, end: 720), among: entries))      // inside Work, after the call
        #expect(!WeekPlanner.fits(MinuteSpan(start: 570, end: 630), among: entries))     // crosses the call's edge
        #expect(!WeekPlanner.fits(MinuteSpan(start: 990, end: 1050), among: entries))    // crosses Work's end
        #expect(!WeekPlanner.fits(MinuteSpan(start: 1080, end: 1110), among: entries))   // on top of a meeting
        #expect(!WeekPlanner.fits(MinuteSpan(start: 540, end: 1020), among: entries))    // the same span as Work is not nesting
        #expect(WeekPlanner.fits(MinuteSpan(start: 1140, end: 1200), among: entries))    // free evening
        #expect(WeekPlanner.fits(MinuteSpan(start: 480, end: 540), among: []))
    }

    @Test func categoriesAreRecognisedLoosely() {
        #expect(BlockCategory.named("work") == .work)
        #expect(BlockCategory.named("Own projects") == .ownProjects)
        #expect(BlockCategory.named("own_projects") == .ownProjects)
        #expect(BlockCategory.named("FITNESS") == .fitness)
        #expect(BlockCategory.named("meeting") == .work)
    }
}

@Suite("Week advice")
struct WeekAdviceTests {
    let monday = TestSupport.d(2026, 11, 9)

    func context() -> WeekPlanContext {
        let cal = TestSupport.calendar()
        let days = cal.weekDays(containing: monday)
        return WeekPlanContext(
            today: TestSupport.d(2026, 11, 8),
            reviewedWeekLabel: "Nov 2 – 8, 2026", planningWeekLabel: "Nov 9 – 15, 2026",
            review: WeekReview(answers: ["wins": "Shipped the planner", "schedule": "A long run"], energy: 4, updatedAt: Date()),
            reviewedIntentions: ["Protect mornings", ""], reviewedTasksDone: 3, reviewedTasksOpen: ["Call the bank"],
            planningIntentions: ["Finish the brief"], planningTasks: ["Write intro"],
            days: days.map { day in
                WeekPlanContext.Day(date: day, weekdayName: cal.weekday(of: day).shortName,
                                    entries: day == monday ? [.init(title: "Standup", startMinutes: 540, endMinutes: 570, kind: "meeting", category: nil)] : [],
                                    freeSlots: [MinuteSpan(start: 600, end: 1080)])
            },
            visibleStartMinutes: 360, visibleEndMinutes: 1320)
    }

    @Test func renderedContextCarriesTheEssentials() {
        let text = context().rendered(limit: 10_000)
        #expect(text.contains("Reviewing: Nov 2 – 8, 2026"))
        #expect(text.contains("Energy: 4/5"))
        #expect(text.contains("What went well? Shipped the planner"))
        #expect(text.contains("Tasks: 3 done, still open: Call the bank"))
        #expect(text.contains("Mon 2026-11-09: 09:00–09:30 Standup (meeting). Free: 10:00–18:00."))
        #expect(text.contains("Tue 2026-11-10: nothing planned."))
        #expect(!text.contains("What did you learn")) // unanswered questions are left out
        let short = context().rendered(limit: 300)
        #expect(short.count <= 300 && short.hasSuffix("…"))
    }

    @Test func suggestionsAreCheckedAgainstTheWeek() {
        let raw = [
            RawSuggestion(date: "2026-11-10", start: "10:00", end: "11:30", title: "Deep work on the brief", category: "work", reason: "Open morning"),
            RawSuggestion(date: "2026-11-10", start: "17:07", end: "18:00", title: "Run", category: "Fitness", reason: "You asked for a long run"),
            RawSuggestion(date: "2026-11-20", start: "10:00", end: "11:00", title: "Outside the week", category: "work", reason: ""),
            RawSuggestion(date: "2026-11-11", start: "10:00", end: "10:05", title: "Too short", category: "work", reason: ""),
            RawSuggestion(date: "2026-11-11", start: "half past", end: "11:00", title: "Unreadable time", category: "work", reason: ""),
            RawSuggestion(date: "2026-11-11", start: "10:00", end: "11:00", title: "   ", category: "work", reason: "no title"),
            RawSuggestion(date: "2026-11-09", start: "09:15", end: "09:45", title: "Over the standup", category: "work", reason: ""),
        ]
        let advice = WeekAdvice.make(message: "  Looks balanced.\n", raw: raw, context: context())
        #expect(advice.message == "Looks balanced.")
        #expect(advice.suggestions.map(\.title) == ["Deep work on the brief", "Run"])
        #expect(advice.suggestions[1].startMinutes == 1020 && advice.suggestions[1].endMinutes == 1080) // snapped to the quarter hour
        #expect(advice.suggestions[1].category == .fitness)
        #expect(advice.suggestions[0].draft.date == TestSupport.d(2026, 11, 10))
    }

    @Test func claudeRepliesAreParsedEvenWhenWrapped() {
        let fenced = """
        Here you go:
        ```json
        {"message": "Two open mornings.", "suggestions": [{"date": "2026-11-10", "start": "10:00", "end": "12:00", "title": "Deep work", "category": "work", "reason": "Open"}]}
        ```
        """
        let parsed = ClaudeWeekAdvisor.parse(fenced)
        #expect(parsed.message == "Two open mornings.")
        #expect(parsed.suggestions.count == 1 && parsed.suggestions[0].title == "Deep work")
        let prose = ClaudeWeekAdvisor.parse("I couldn't find anything to add this week.")
        #expect(prose.message == "I couldn't find anything to add this week." && prose.suggestions.isEmpty)
        let broken = ClaudeWeekAdvisor.parse("{\"message\": 42}")
        #expect(broken.suggestions.isEmpty && broken.message.contains("42"))
    }

    @Test func claudeRequestCarriesKeyVersionAndConversation() throws {
        let client = ClaudeClient(apiKey: "sk-ant-test", model: "claude-opus-5-5")
        let transcript = [AdvisorTurn(role: .assistant, text: "Looks fine."), AdvisorTurn(role: .user, text: "Add a run?")]
        let messages = ClaudeWeekAdvisor.messages(context: context(), transcript: transcript)
        #expect(messages.map(\.role) == ["user", "assistant", "user"])
        #expect(messages[0].content.hasSuffix("Check the plan for the coming week."))
        #expect(messages[2].content == "Add a run?")

        let request = try client.urlRequest(system: ClaudeWeekAdvisor.system, messages: messages, maxTokens: 1_500)
        #expect(request.url == ClaudeClient.endpoint)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == ClaudeClient.apiVersion)
        let bodyData = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(body["model"] as? String == "claude-opus-5-5")
        #expect(body["max_tokens"] as? Int == 1_500)
        #expect((body["system"] as? String)?.contains("JSON") == true)
        #expect((body["messages"] as? [[String: Any]])?.count == 3)

        let reply = #"{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"thinking","thinking":"..."},{"type":"text","text":"{\"message\": \"ok\", \"suggestions\": []}"}],"stop_reason":"end_turn"}"#
        #expect(try ClaudeClient.text(from: Data(reply.utf8)) == "{\"message\": \"ok\", \"suggestions\": []}")
    }
}

@Suite("Weekly review storage", .serialized)
@MainActor
struct WeekReviewStorageTests {
    let week = TestSupport.d(2026, 11, 2)

    @Test func reviewIsSavedOnItsWeekAndTravelsInBackups() throws {
        let store = try TestSupport.store()
        #expect(store.weekReview(for: week) == nil)
        var review = WeekReview(updatedAt: Date(timeIntervalSince1970: 1_762_000_000))
        review.setAnswer("Shipped projects", for: "wins", now: Date(timeIntervalSince1970: 1_762_000_000))
        review.energy = 4
        store.setWeekReview(review, for: week)
        store.flush()
        #expect(store.weekReview(for: week)?.answer("wins") == "Shipped projects")
        #expect(store.weekReview(for: week)?.energy == 4)
        #expect(store.weekReview(for: week)?.isCompleted == false)

        // An otherwise blank week page survives because it holds the review.
        let reopened = PlannerStore(container: store.container, calendar: TestSupport.calendar())
        #expect(reopened.weekReview(for: week)?.answer("wins") == "Shipped projects")

        let doc = try PlannerStore.decodeBackup(try store.exportBackup())
        #expect(doc.weeks.first { $0.weekStart == week }?.review?.energy == 4)
        let other = try TestSupport.store()
        try other.importBackup(doc)
        #expect(other.weekReview(for: week)?.answer("wins") == "Shipped projects")

        // Blank answers are dropped; an empty review removes the column, and the page with it.
        review.setAnswer("   ", for: "wins")
        review.energy = nil
        #expect(review.isEmpty)
        store.setWeekReview(review, for: week)
        store.flush()
        #expect(store.weekReview(for: week) == nil)
        #expect(store.weekRecord(for: week) == nil)
    }

    @Test func completingTheReviewBumpsTheRevision() throws {
        let store = try TestSupport.store()
        var review = WeekReview(answers: ["wins": "yes"], updatedAt: Date())
        store.setWeekReview(review, for: week)
        let before = store.revision
        review.answers["friction"] = "no"
        store.setWeekReview(review, for: week)
        #expect(store.revision == before) // typing an answer does not redraw the planner
        review.completedAt = Date()
        store.setWeekReview(review, for: week)
        #expect(store.revision == before + 1)
        #expect(store.weekReview(for: week)?.isCompleted == true)
    }
}
