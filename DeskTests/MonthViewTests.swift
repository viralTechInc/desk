import Testing
import Foundation
@testable import Desk

@MainActor
@Suite("Month view")
struct MonthViewTests {
    let cal = TestSupport.calendar()

    private func state(on date: LocalDate) -> AppState {
        let state = AppState(calendar: cal, now: cal.noon(TestSupport.d(2026, 12, 28)))
        state.select(date)
        state.show(.month)
        return state
    }

    @Test func gridCoversTheMonthInWholeWeeks() {
        for month in 1...12 {
            let weeks = cal.monthGrid(containing: TestSupport.d(2026, month, 15))
            let days = weeks.flatMap { $0 }
            #expect((4...6).contains(weeks.count))
            #expect(weeks.allSatisfy { $0.count == 7 && cal.weekday(of: $0[0]) == cal.firstWeekday })
            #expect(days.first! <= TestSupport.d(2026, month, 1))
            #expect(days.last! >= cal.adding(days: -1, to: cal.adding(months: 1, to: TestSupport.d(2026, month, 1))))
            #expect(Set(days).count == days.count)
        }
    }

    @Test func arrowsMoveByMonth() {
        let state = state(on: TestSupport.d(2026, 12, 31))
        state.goNext()
        #expect(state.selectedDate == TestSupport.d(2027, 1, 31))
        state.goNext()   // February has no 31st
        #expect(state.selectedDate == TestSupport.d(2027, 2, 28))
        state.goPrevious()
        #expect(state.selectedDate == TestSupport.d(2027, 1, 28))
        state.goToToday()
        #expect(state.selectedDate == TestSupport.d(2026, 12, 28) && state.viewMode == .month)
    }

    @Test func newBlocksLandOnTheHighlightedDay() {
        let slot = state(on: TestSupport.d(2026, 12, 10)).defaultNewBlockSlot()
        #expect(slot.date == TestSupport.d(2026, 12, 10) && slot.start == 9 * 60)
    }

    @Test func blocksOutsideTheSelectedWeekCanBeCopied() throws {
        let store = try TestSupport.store()
        let state = state(on: TestSupport.d(2026, 12, 2))
        let occ = try #require(store.createBlock(BlockDraft(title: "Dentist", date: TestSupport.d(2026, 12, 29), startMinutes: 600, endMinutes: 660)))
        state.selectedOccurrenceID = occ.id
        #expect(store.occurrence(withID: occ.id, in: state.visibleRange) != nil)
    }

    @Test func theBlockBeingEditedAlwaysShows() {
        let entries = (0..<5).map { i in
            ScheduleEntry.block(EventOccurrence(source: .single(blockID: UUID()), date: TestSupport.d(2026, 12, 1), title: "\(i)",
                                                startMinutes: i * 60, endMinutes: i * 60 + 60, category: .work, note: "", isException: false))
        }
        #expect(MonthLayout.visible(entries, capacity: 3, pinnedID: nil).map(\.title) == ["0", "1", "2"])
        #expect(MonthLayout.visible(entries, capacity: 3, pinnedID: entries[1].id).map(\.title) == ["0", "1", "2"])
        #expect(MonthLayout.visible(entries, capacity: 3, pinnedID: entries[4].id).map(\.title) == ["0", "1", "4"])
        #expect(MonthLayout.capacity(rowHeight: 20) == 1)
    }
}
