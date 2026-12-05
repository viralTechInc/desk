import Testing
import Foundation
@testable import Desk

@Suite("RecurrenceEngine")
struct RecurrenceTests {
    let cal = TestSupport.calendar()
    let ruleID = UUID()

    func rule(weekdays: WeekdaySet = .weekdays, start: LocalDate = TestSupport.d(2026, 10, 5), end: LocalDate? = nil) -> RuleInput {
        RuleInput(id: ruleID, title: "Deep work", category: .work, note: "", startMinutes: 480, endMinutes: 720,
                  weekdays: weekdays, effectiveStart: start, effectiveEnd: end)
    }

    func expand(_ range: ClosedRange<LocalDate>, rules: [RuleInput], overrides: [OverrideInput] = [], singles: [SingleBlockInput] = []) -> [EventOccurrence] {
        RecurrenceEngine.occurrences(in: range, rules: rules, overrides: overrides, singles: singles, calendar: cal)
    }

    @Test func weeklyRuleAppearsOnLaterWeeks() {
        let week = TestSupport.d(2026, 11, 2)...TestSupport.d(2026, 11, 8)
        let occ = expand(week, rules: [rule()])
        #expect(occ.count == 5)
        #expect(occ.map(\.date) == (0..<5).map { cal.adding(days: $0, to: TestSupport.d(2026, 11, 2)) })
        #expect(occ.allSatisfy { $0.isRecurring && !$0.isException })
        let farFuture = TestSupport.d(2027, 6, 7)...TestSupport.d(2027, 6, 13)
        #expect(expand(farFuture, rules: [rule()]).count == 5)
    }

    @Test func effectiveRangeIsRespected() {
        let before = TestSupport.d(2026, 9, 28)...TestSupport.d(2026, 10, 4)
        #expect(expand(before, rules: [rule()]).isEmpty)
        let bounded = rule(end: TestSupport.d(2026, 11, 4))
        let week = TestSupport.d(2026, 11, 2)...TestSupport.d(2026, 11, 8)
        #expect(expand(week, rules: [bounded]).map(\.date.day) == [2, 3, 4])
    }

    @Test func cancelledOverrideRemovesOneOccurrence() {
        let week = TestSupport.d(2026, 11, 2)...TestSupport.d(2026, 11, 8)
        let cancel = OverrideInput(ruleID: ruleID, originalDate: TestSupport.d(2026, 11, 4), isCancelled: true,
                                   date: nil, title: nil, startMinutes: nil, endMinutes: nil, category: nil, note: nil)
        let occ = expand(week, rules: [rule()], overrides: [cancel])
        #expect(occ.count == 4)
        #expect(!occ.contains { $0.date.day == 4 })
    }

    @Test func partialOverrideFollowsSeriesForUnsetFields() {
        let week = TestSupport.d(2026, 11, 2)...TestSupport.d(2026, 11, 8)
        let shorten = OverrideInput(ruleID: ruleID, originalDate: TestSupport.d(2026, 11, 4), isCancelled: false,
                                    date: nil, title: nil, startMinutes: nil, endMinutes: 600, category: nil, note: nil)
        var r = rule()
        r.title = "Renamed series"
        let occ = expand(week, rules: [r], overrides: [shorten])
        let wed = occ.first { $0.date.day == 4 }!
        #expect(wed.endMinutes == 600)
        #expect(wed.startMinutes == 480)
        #expect(wed.title == "Renamed series")
        #expect(wed.isException)
    }

    @Test func movedOccurrenceShowsOnNewDateOnly() {
        let move = OverrideInput(ruleID: ruleID, originalDate: TestSupport.d(2026, 11, 4), isCancelled: false,
                                 date: TestSupport.d(2026, 11, 7), title: nil, startMinutes: 540, endMinutes: 780, category: nil, note: nil)
        let week = TestSupport.d(2026, 11, 2)...TestSupport.d(2026, 11, 8)
        let occ = expand(week, rules: [rule()], overrides: [move])
        #expect(occ.count == 5)
        #expect(!occ.contains { $0.date.day == 4 })
        let sat = occ.first { $0.date.day == 7 }!
        #expect(sat.startMinutes == 540)
        if case .recurring(_, let original) = sat.source { #expect(original == TestSupport.d(2026, 11, 4)) } else { Issue.record("expected recurring") }

        // Querying only the destination day still finds the moved occurrence.
        let satOnly = expand(TestSupport.d(2026, 11, 7)...TestSupport.d(2026, 11, 7), rules: [rule()], overrides: [move])
        #expect(satOnly.count == 1 && satOnly[0].date.day == 7)
        // Querying only the original day finds nothing.
        let wedOnly = expand(TestSupport.d(2026, 11, 4)...TestSupport.d(2026, 11, 4), rules: [rule()], overrides: [move])
        #expect(wedOnly.isEmpty)
    }

    @Test func orphanOverrideIsIgnored() {
        // Wednesday override but rule no longer includes Wednesday.
        let shorten = OverrideInput(ruleID: ruleID, originalDate: TestSupport.d(2026, 11, 4), isCancelled: false,
                                    date: nil, title: "X", startMinutes: nil, endMinutes: nil, category: nil, note: nil)
        let week = TestSupport.d(2026, 11, 2)...TestSupport.d(2026, 11, 8)
        let occ = expand(week, rules: [rule(weekdays: WeekdaySet([.monday, .friday]))], overrides: [shorten])
        #expect(occ.count == 2)
        #expect(!occ.contains { $0.title == "X" })
    }

    @Test func singlesAndRulesMergeSorted() {
        let single = SingleBlockInput(id: UUID(), date: TestSupport.d(2026, 11, 2), title: "Dentist", category: .admin,
                                      note: "", startMinutes: 420, endMinutes: 480)
        let day = TestSupport.d(2026, 11, 2)...TestSupport.d(2026, 11, 2)
        let occ = expand(day, rules: [rule()], singles: [single])
        #expect(occ.map(\.title) == ["Dentist", "Deep work"])
    }

    @Test func dstWeekExpandsSevenDays() {
        // The week containing the fall-back Sunday (Nov 1, 2026).
        let week = TestSupport.d(2026, 10, 26)...TestSupport.d(2026, 11, 1)
        let occ = expand(week, rules: [rule(weekdays: .everyDay)])
        #expect(occ.count == 7)
        #expect(Set(occ.map(\.date)).count == 7)
        let spring = TestSupport.d(2027, 3, 8)...TestSupport.d(2027, 3, 14)
        #expect(expand(spring, rules: [rule(weekdays: .everyDay)]).count == 7)
    }
}

@Suite("OverlapLayout")
struct OverlapLayoutTests {
    func occ(_ id: String, _ s: Int, _ e: Int) -> EventOccurrence {
        EventOccurrence(source: .single(blockID: UUID()), date: TestSupport.d(2026, 11, 2), title: id,
                        startMinutes: s, endMinutes: e, category: .work, note: "", isException: false)
    }

    @Test func nonOverlappingEventsGetFullWidth() {
        let laid = OverlapLayout.layout([occ("a", 480, 540), occ("b", 540, 600)])
        #expect(laid.allSatisfy { $0.columnCount == 1 })
    }

    @Test func overlappingEventsSplitColumns() {
        let laid = OverlapLayout.layout([occ("a", 480, 600), occ("b", 540, 660), occ("c", 660, 720)])
        let byTitle = Dictionary(uniqueKeysWithValues: laid.map { ($0.event.title, $0) })
        #expect(byTitle["a"]!.columnCount == 2 && byTitle["a"]!.column == 0)
        #expect(byTitle["b"]!.columnCount == 2 && byTitle["b"]!.column == 1)
        #expect(byTitle["c"]!.columnCount == 1)
        #expect(laid.allSatisfy { $0.depth == 0 && !$0.isContainer })
    }

    @Test func containedEventsNestInsteadOfSplitting() {
        let laid = OverlapLayout.layout([occ("Work", 480, 1020), occ("Call", 600, 660), occ("Lunch", 720, 780)])
        let byTitle = Dictionary(uniqueKeysWithValues: laid.map { ($0.event.title, $0) })
        #expect(byTitle["Work"]!.columnCount == 1 && byTitle["Work"]!.isContainer && byTitle["Work"]!.depth == 0)
        #expect(byTitle["Call"]!.columnCount == 1 && byTitle["Call"]!.depth == 1 && !byTitle["Call"]!.isContainer)
        #expect(byTitle["Lunch"]!.columnCount == 1 && byTitle["Lunch"]!.depth == 1)
        let work = OverlapLayout.horizontalFrame(of: byTitle["Work"]!, inner: 200)
        let call = OverlapLayout.horizontalFrame(of: byTitle["Call"]!, inner: 200)
        #expect(work.x == 0 && work.width == 200)
        #expect(call.x == OverlapLayout.nestInset && call.width == 200 - 2 * OverlapLayout.nestInset)
    }

    @Test func peersInsideAContainerStillShareTheWidth() {
        let laid = OverlapLayout.layout([occ("Work", 480, 1020), occ("a", 600, 660), occ("b", 630, 690)])
        let byTitle = Dictionary(uniqueKeysWithValues: laid.map { ($0.event.title, $0) })
        #expect(byTitle["Work"]!.columnCount == 1)
        #expect(byTitle["a"]!.columnCount == 2 && byTitle["a"]!.column == 0 && byTitle["a"]!.depth == 1)
        #expect(byTitle["b"]!.columnCount == 2 && byTitle["b"]!.column == 1 && byTitle["b"]!.depth == 1)
    }

    @Test func identicalSpansArePeersNotNesting() {
        let laid = OverlapLayout.layout([occ("a", 480, 540), occ("b", 480, 540)])
        #expect(laid.allSatisfy { $0.columnCount == 2 && $0.depth == 0 && !$0.isContainer })
    }

    @Test func nestedContainersStack() {
        let laid = OverlapLayout.layout([occ("Work", 480, 1020), occ("Focus", 540, 720), occ("Call", 600, 630)])
        let byTitle = Dictionary(uniqueKeysWithValues: laid.map { ($0.event.title, $0) })
        #expect(byTitle["Work"]!.depth == 0 && byTitle["Work"]!.isContainer)
        #expect(byTitle["Focus"]!.depth == 1 && byTitle["Focus"]!.isContainer)
        #expect(byTitle["Call"]!.depth == 2 && !byTitle["Call"]!.isContainer)
        let call = OverlapLayout.horizontalFrame(of: byTitle["Call"]!, inner: 200)
        #expect(call.x == 2 * OverlapLayout.nestInset && call.width == 200 - 4 * OverlapLayout.nestInset)
    }

    @Test func threeWayOverlapAndReuse() {
        // "a" contains the others, so it is a band behind them; b, c and d share the width.
        let laid = OverlapLayout.layout([occ("a", 480, 720), occ("b", 480, 540), occ("c", 540, 600), occ("d", 500, 560)])
        let byTitle = Dictionary(uniqueKeysWithValues: laid.map { ($0.event.title, $0) })
        #expect(byTitle["a"]!.columnCount == 1 && byTitle["a"]!.isContainer)
        #expect(byTitle["b"]!.column == 0 && byTitle["b"]!.columnCount == 2 && byTitle["b"]!.depth == 1)
        #expect(byTitle["d"]!.column == 1 && byTitle["d"]!.columnCount == 2)
        #expect(byTitle["c"]!.column == 0 && byTitle["c"]!.columnCount == 2) // reuses b's column after b ends
    }

    @Test func shortBlocksNeverCoverTheNextOne() {
        // Fit-to-window: 40 pt per hour, so 15 minutes is 10 pt — under the 16 pt floor.
        let g = TimelineGeometry(startHour: 6, endHour: 22, hourHeight: 40)
        let laid = OverlapLayout.layout([occ("Meditation", 720, 735), occ("Eat", 735, 780), occ("Later", 900, 915)])
        let byTitle = Dictionary(uniqueKeysWithValues: laid.map { ($0.event.title, $0) })
        let meditation = OverlapLayout.visualHeight(of: byTitle["Meditation"]!, among: laid, geometry: g, floor: 16)
        #expect(meditation == 8)                        // true height (10 − 2), no spill into Eat
        let later = OverlapLayout.visualHeight(of: byTitle["Later"]!, among: laid, geometry: g, floor: 16)
        #expect(later == 16)                            // nothing after it: gets the floor
        let eat = OverlapLayout.visualHeight(of: byTitle["Eat"]!, among: laid, geometry: g, floor: 16)
        #expect(eat == 28)                              // long enough: natural height
        // A side-by-side neighbour in another lane does not cap the height.
        let lanes = OverlapLayout.layout([occ("a", 720, 735), occ("b", 720, 800), occ("c", 735, 800)])
        let a = lanes.first { $0.event.title == "a" }!
        #expect(OverlapLayout.visualHeight(of: a, among: lanes, geometry: g, floor: 16) == 8)
    }

    @Test func containerLabelKeepsToTheRoomAboveWhatSitsInside() {
        // Fit-to-window: 30 pt per hour.
        let g = TimelineGeometry(startHour: 6, endHour: 22, hourHeight: 30)
        func room(_ title: String, in items: [EventOccurrence]) -> CGFloat? {
            let laid = OverlapLayout.layout(items)
            return OverlapLayout.labelRoom(of: laid.first { $0.event.title == title }!, among: laid, geometry: g)
        }
        // A call two hours into "Work": 60 pt above it, less the 2 pt gap.
        #expect(room("Work", in: [occ("Work", 480, 1020), occ("Call", 600, 660), occ("Lunch", 720, 780)]) == 58)
        // A partner's block half an hour in leaves a thin strip; one that starts with the
        // container leaves nothing, so the container shows no words under it.
        let thin = room("Dinner", in: [occ("Dinner", 1140, 1260), occ("Pilates", 1170, 1230)])
        #expect(thin == 13 && BlockLabelStrip.hidesLabel(in: thin))
        let none = room("Family time", in: [occ("Family time", 600, 840), occ("Team sync", 600, 660)])
        #expect(none == 0 && BlockLabelStrip.hidesLabel(in: none))
        // Blocks with nothing inside them, and blocks that only share the width, keep the lot.
        #expect(room("Call", in: [occ("Work", 480, 1020), occ("Call", 600, 660)]) == nil)
        #expect(room("a", in: [occ("a", 480, 600), occ("b", 540, 660)]) == nil)
        #expect(!BlockLabelStrip.hidesLabel(in: nil))
        // The label is laid out for the strip, not the whole block.
        #expect(BlockLabelStrip.labelHeight(block: 268, room: 58) == 58)
        #expect(BlockLabelStrip.labelHeight(block: 28, room: nil) == 28)
    }

    @Test func geometryMapsMinutesToPoints() {
        let g = TimelineGeometry(startHour: 6, endHour: 22, hourHeight: 64)
        #expect(g.y(forMinutes: 6 * 60) == 0)
        #expect(g.y(forMinutes: 7 * 60) == 64)
        #expect(g.minutes(forY: 96) == 7 * 60 + 30)
        #expect(g.snappedMinutes(forY: 100) == 7 * 60 + 30)
        #expect(g.totalHeight == CGFloat(1024))
        let late = occ("late", 23 * 60, 23 * 60 + 30)
        #expect(g.expanded(toInclude: [late]).endHour == 24)
        let early = occ("early", 4 * 60 + 30, 5 * 60)
        #expect(g.expanded(toInclude: [early]).startHour == 4)
    }
}
