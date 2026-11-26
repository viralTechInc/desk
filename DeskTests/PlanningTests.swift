import Testing
import Foundation
@testable import Desk

@Suite("Week carry-over", .serialized)
@MainActor
struct WeekCarryOverTests {
    let w1 = TestSupport.d(2026, 10, 26)
    let w2 = TestSupport.d(2026, 11, 2)
    let w3 = TestSupport.d(2026, 11, 9)

    @Test func openTasksMoveAndLatestNotesAreCopied() throws {
        let store = try TestSupport.store()
        let e1 = store.weekEditor(for: w1)
        e1.brainDump = "old ideas"
        e1.tasks.addTask("Done long ago")
        e1.tasks.toggle(id: e1.tasks[0].id, on: w1)
        e1.tasks.addTask("Still open")
        let e2 = store.weekEditor(for: w2)
        e2.brainDump = "last week notes"
        e2.tasks.addTask("Carry me")
        e2.tasks.addTask("Finished")
        e2.tasks.toggle(id: e2.tasks[1].id, on: w2)
        store.flush()

        #expect(store.carryOverWeek(into: w3) == true)
        let e3 = store.weekEditor(for: w3)
        #expect(e3.tasks.map(\.text) == ["Still open", "Carry me"])
        #expect(e3.brainDump == "last week notes")
        // Earlier weeks keep what was finished on them, and their notes stay as a record.
        #expect(store.weekEditor(for: w1).tasks.map(\.text) == ["Done long ago"])
        #expect(store.weekEditor(for: w2).tasks.map(\.text) == ["Finished"])
        #expect(store.weekEditor(for: w2).brainDump == "last week notes")
        store.flush()
        #expect(store.weekRecord(for: w3)?.carriedFrom == w2)

        // Once per week: a second pass changes nothing, and clearing the notes keeps it that way.
        #expect(store.carryOverWeek(into: w3) == false)
        #expect(store.weekEditor(for: w3).tasks.count == 2)
        e3.brainDump = ""
        store.flush()
        #expect(store.carryOverWeek(into: w3) == false)
        #expect(store.weekEditor(for: w3).brainDump == "")
        #expect(store.weekRecord(for: w3)?.carriedFrom == w2)
    }

    @Test func notesGoAboveWhatWasAlreadyWritten() throws {
        let store = try TestSupport.store()
        store.weekEditor(for: w2).brainDump = "from last week"
        store.weekEditor(for: w3).brainDump = "planned ahead"
        store.flush()
        #expect(store.carryOverWeek(into: w3) == true)
        #expect(store.weekEditor(for: w3).brainDump == "from last week\n\nplanned ahead")
    }

    @Test func nothingToCarryLeavesTheWeekUnmarked() throws {
        let store = try TestSupport.store()
        #expect(store.carryOverWeek(into: w3) == false)
        #expect(store.weekRecord(for: w3) == nil)
        // An earlier week with only intentions has nothing to hand on either.
        store.weekEditor(for: w2).setIntention("Rest", at: 0)
        store.flush()
        #expect(store.carryOverWeek(into: w3) == false)
        #expect(store.weekRecord(for: w3) == nil)
    }

    @Test func carriedFromSurvivesBackupAndReopening() throws {
        let store = try TestSupport.store()
        store.weekEditor(for: w2).brainDump = "notes"
        store.flush()
        store.carryOverWeek(into: w3)
        store.flush()
        let reopened = PlannerStore(container: store.container, calendar: TestSupport.calendar())
        #expect(reopened.weekRecord(for: w3)?.carriedFrom == w2)
        #expect(reopened.carryOverWeek(into: w3) == false)

        let doc = try PlannerStore.decodeBackup(try store.exportBackup())
        #expect(doc.weeks.first { $0.weekStart == w3 }?.carriedFrom == w2)
        #expect(doc.weeks.first { $0.weekStart == w2 }?.carriedFrom == nil)
    }
}

@Suite("Copy and paste blocks", .serialized)
@MainActor
struct CopyPasteTests {
    let cal = TestSupport.calendar()
    let monday = TestSupport.d(2026, 11, 2)

    private func actions(_ store: PlannerStore) -> (AppActions, AppState) {
        let appState = AppState(calendar: cal, now: Date(timeIntervalSince1970: 1_762_000_000))
        let settings = AppSettings(defaults: UserDefaults(suiteName: "desk.tests.paste-\(UUID().uuidString)")!)
        return (AppActions(store: store, appState: appState, settings: settings), appState)
    }

    @Test func pasteLandsOnTheDayBeingViewed() throws {
        let store = try TestSupport.store()
        let (actions, appState) = actions(store)
        appState.showDay(monday)
        let occ = try #require(store.createBlock(BlockDraft(title: "Dentist", date: monday, startMinutes: 900, endMinutes: 960, category: .admin, note: "bring card")))
        actions.copy(occ)
        #expect(appState.copiedBlock?.title == "Dentist")
        #expect(appState.selectedOccurrenceID == occ.id)

        // Same day: the copy goes right after the original rather than on top of it.
        actions.pasteCopiedBlock()
        #expect(store.occurrences(on: monday).map(\.startMinutes) == [900, 960])
        #expect(store.occurrences(on: monday).allSatisfy { $0.title == "Dentist" && $0.category == .admin && $0.note == "bring card" })

        // Another day: the copied time.
        let wednesday = TestSupport.d(2026, 11, 4)
        appState.showDay(wednesday)
        actions.pasteCopiedBlock()
        let pasted = try #require(store.occurrences(on: wednesday).first)
        #expect(pasted.startMinutes == 900 && pasted.endMinutes == 960)
        #expect(appState.selectedOccurrenceID == pasted.id)

        // Week view: the same weekday of the week on screen.
        appState.select(TestSupport.d(2026, 11, 11))
        appState.show(.week)
        actions.pasteCopiedBlock()
        #expect(store.occurrences(on: TestSupport.d(2026, 11, 9)).first?.title == "Dentist")
        #expect(store.occurrences(on: TestSupport.d(2026, 11, 11)).isEmpty)

        store.undoManager.undo()
        #expect(store.occurrences(on: TestSupport.d(2026, 11, 9)).isEmpty)
    }

    @Test func routineOccurrenceCopiesAsAOneOffBlock() throws {
        let store = try TestSupport.store()
        let (actions, appState) = actions(store)
        let gym = try #require(store.createBlock(BlockDraft(title: "Gym", date: monday, startMinutes: 420, endMinutes: 480,
                                                             category: .fitness, weekdays: WeekdaySet([.monday, .wednesday]))))
        appState.showDay(monday)
        actions.copy(gym)
        appState.showDay(TestSupport.d(2026, 11, 3))
        actions.pasteCopiedBlock()
        let tuesday = try #require(store.occurrences(on: TestSupport.d(2026, 11, 3)).first)
        #expect(tuesday.title == "Gym" && !tuesday.isRecurring)
        // Nothing to paste when nothing was copied.
        appState.copiedBlock = nil
        actions.pasteCopiedBlock()
        #expect(store.occurrences(on: TestSupport.d(2026, 11, 3)).count == 1)
    }

    @Test func pasteFromProjectsShowsTheDay() throws {
        let store = try TestSupport.store()
        let (actions, appState) = actions(store)
        appState.showDay(monday)
        let occ = try #require(store.createBlock(BlockDraft(title: "Review", date: monday, startMinutes: 600, endMinutes: 660)))
        actions.copy(occ)
        appState.select(TestSupport.d(2026, 11, 5))
        appState.show(.projects)
        actions.pasteCopiedBlock()
        #expect(appState.viewMode == .day)
        #expect(store.occurrences(on: TestSupport.d(2026, 11, 5)).first?.title == "Review")
    }
}
