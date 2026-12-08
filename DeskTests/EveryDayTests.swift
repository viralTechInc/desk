import Testing
import Foundation
@testable import Desk

@Suite("Every day checklist")
struct DailyChecklistTests {
    let d1 = TestSupport.d(2026, 12, 1)
    let d2 = TestSupport.d(2026, 12, 2)
    let d3 = TestSupport.d(2026, 12, 3)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func habit(_ text: String, _ order: Int, from start: LocalDate, until end: LocalDate? = nil) -> HabitRecord {
        HabitRecord(text: text, sortOrder: order, startsOn: start, endsAfter: end, createdAt: t0)
    }

    @Test func aDayShowsTheHabitsCurrentOnItInListOrder() {
        let walk = habit("Walk", 1, from: d1), meds = habit("Meds", 0, from: d1), read = habit("Read", 2, from: d2)
        let lines = DailyChecklist.lines(on: d1, habits: [walk, meds, read], checks: [])
        #expect(lines.map(\.text) == ["Meds", "Walk"])
        #expect(DailyChecklist.lines(on: d3, habits: [walk, meds, read], checks: []).map(\.text) == ["Meds", "Walk", "Read"])
    }

    @Test func aTickedHabitKeepsItsWordsAndOutlivesTheList() {
        var meds = habit("Meds", 0, from: d1)
        let checks = DailyChecklist.toggling(meds.id, on: d2, habits: [meds], checks: [], now: t0)
        #expect(checks.count == 1)

        // Renamed afterwards: the ticked day keeps the old words, other days show the new ones.
        meds.text = "Vitamins"
        #expect(DailyChecklist.lines(on: d2, habits: [meds], checks: checks).map(\.text) == ["Meds"])
        #expect(DailyChecklist.lines(on: d3, habits: [meds], checks: []).map(\.text) == ["Vitamins"])

        // Ended before that day: still shown there, because it was ticked off.
        meds.endsAfter = d1
        let lines = DailyChecklist.lines(on: d2, habits: [meds], checks: checks)
        #expect(lines == [HabitLine(id: meds.id, text: "Meds", isDone: true)])
        #expect(DailyChecklist.lines(on: d3, habits: [meds], checks: []).isEmpty)
    }

    @Test func togglingTwiceLeavesNothingAndUnknownHabitsAreIgnored() {
        let meds = habit("Meds", 0, from: d2)
        let on = DailyChecklist.toggling(meds.id, on: d2, habits: [meds], checks: [], now: t0)
        #expect(DailyChecklist.toggling(meds.id, on: d2, habits: [meds], checks: on, now: t0).isEmpty)
        // Not on the list yet that day, or not a habit at all.
        #expect(DailyChecklist.toggling(meds.id, on: d1, habits: [meds], checks: [], now: t0).isEmpty)
        #expect(DailyChecklist.toggling(UUID(), on: d2, habits: [meds], checks: [], now: t0).isEmpty)
    }

    @Test func checksSurviveThePageRowAndOldBackupsStillLoad() throws {
        let check = HabitCheck(id: UUID(), text: "Meds", doneAt: Date(timeIntervalSince1970: 1_800_000_000))
        #expect([HabitCheck].fromStorage([check].storageJSON) == [check])
        #expect([HabitCheck]().storageJSON == nil)

        let old = #"{"date":"2026-12-01","priorities":[],"brainDump":"","createdAt":"2026-12-01T10:00:00Z","updatedAt":"2026-12-01T10:00:00Z"}"#
        let page = try BackupDocument.decoder().decode(PageRecord.self, from: Data(old.utf8))
        #expect(page.habits.isEmpty)
    }
}

@Suite("Every day in the store", .serialized)
@MainActor
struct EveryDayStoreTests {
    // TestSupport's clock reads 2025-11-01 in Toronto.
    let today = TestSupport.d(2025, 11, 1)
    var yesterday: LocalDate { TestSupport.d(2025, 10, 31) }
    var tomorrow: LocalDate { TestSupport.d(2025, 11, 2) }

    @Test func addTickAndPrune() throws {
        let store = try TestSupport.store()
        #expect(store.addHabit("   ") == nil)
        let meds = try #require(store.addHabit(" Meds "))
        let walk = try #require(store.addHabit("Walk"))
        #expect(store.currentHabits().map(\.text) == ["Meds", "Walk"])
        #expect(store.habitLines(on: yesterday).isEmpty)   // added today: earlier days never had it
        #expect(store.habitLines(on: tomorrow).map(\.text) == ["Meds", "Walk"])

        store.toggleHabit(walk.id, on: today)
        store.flush()
        #expect(store.habitLines(on: today).map(\.isDone) == [false, true])
        #expect(store.pageRecord(for: today)?.habits.map(\.id) == [walk.id])

        // Unticking the only tick leaves a blank page, which goes away.
        store.toggleHabit(walk.id, on: today)
        store.flush()
        #expect(store.pageRecord(for: today) == nil)
        _ = meds
    }

    @Test func removingEndsAHabitButEarlierDaysKeepIt() throws {
        let store = try TestSupport.store()
        // A habit that has been on the list for a while.
        var old = HabitRecord(text: "Meds", sortOrder: 0, startsOn: TestSupport.d(2025, 10, 1), createdAt: Date(timeIntervalSince1970: 0))
        var doc = store.backupDocument()
        doc.habits = [old]
        store.insert(doc)
        store.afterBulkChange()
        let fresh = try #require(store.addHabit("Stretch"))

        store.toggleHabit(old.id, on: today)
        store.removeHabit(old.id)
        store.removeHabit(fresh.id)

        #expect(store.currentHabits().isEmpty)
        // Added today and removed today: gone for good.
        #expect(store.habitRecords().map(\.id) == [old.id])
        old.endsAfter = yesterday
        #expect(store.habitRecords().first?.endsAfter == yesterday)
        // Yesterday keeps it; today keeps it only because it was ticked; tomorrow is clear.
        #expect(store.habitLines(on: yesterday).map(\.text) == ["Meds"])
        #expect(store.habitLines(on: today) == [HabitLine(id: old.id, text: "Meds", isDone: true)])
        #expect(store.habitLines(on: tomorrow).isEmpty)
    }

    @Test func renameAndReorder() throws {
        let store = try TestSupport.store()
        let a = try #require(store.addHabit("A"))
        _ = store.addHabit("B")
        _ = store.addHabit("C")
        store.moveHabits(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(store.currentHabits().map(\.text) == ["C", "A", "B"])
        store.renameHabit(a.id, to: "  ")
        store.renameHabit(a.id, to: "Apples")
        #expect(store.currentHabits().map(\.text) == ["C", "Apples", "B"])
    }

    @Test func backupRoundTripAndSyncApply() throws {
        let store = try TestSupport.store()
        let meds = try #require(store.addHabit("Meds"))
        store.toggleHabit(meds.id, on: today)
        let doc = store.backupDocument()
        #expect(doc.habits.map(\.text) == ["Meds"])

        let data = try BackupDocument.encoder().encode(doc)
        let other = try TestSupport.store()
        try other.importBackup(PlannerStore.decodeBackup(data))
        #expect(other.habitLines(on: today) == [HabitLine(id: meds.id, text: "Meds", isDone: true)])

        // Another device unticked it and renamed it.
        var target = other.syncDocument()
        target.pages = []
        target.habits[0].text = "Vitamins"
        #expect(other.applySync(target))
        #expect(other.habitLines(on: today) == [HabitLine(id: meds.id, text: "Vitamins", isDone: false)])
        #expect(other.syncDocument().hasSameContent(as: target))
    }
}
