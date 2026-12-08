import Testing
import Foundation
@testable import Desk

/// One device as the merge engine sees it: a planner (a plain document here, no store) and
/// its replica. `publish` is the file it would write into the folder, `pull` what it does
/// with the files it reads there.
private struct Peer {
    var replica: SyncReplica
    var doc = BackupDocument(exportedAt: Date(timeIntervalSince1970: 0), timeZone: "UTC",
                             pages: [], weeks: [], blocks: [], rules: [], overrides: [])

    init(_ id: String) { replica = SyncReplica(deviceID: id) }

    mutating func publish(at time: Date) throws -> SyncDocument {
        replica.absorb(doc, now: time)
        let file = replica.file(name: replica.deviceID, now: time, timeZone: "UTC")
        // Through JSON, as it travels.
        return try SyncDocument.decode(SyncDocument.encoder().encode(file))
    }

    mutating func pull(_ files: SyncDocument..., at time: Date) {
        replica.absorb(doc, now: time)
        for file in files { replica.merge(SyncReplica(file)) }
        doc = replica.settle(now: time, timeZone: "UTC")
    }

    func block(_ id: UUID) -> BlockRecord? { doc.blocks.first { $0.id == id } }
    func page(_ date: LocalDate) -> PageRecord? { doc.pages.first { $0.date == date } }
}

@Suite("Sync engine")
struct SyncEngineTests {
    let monday = TestSupport.d(2026, 11, 2)
    let tuesday = TestSupport.d(2026, 11, 3)

    private func t(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

    private func block(_ title: String, on date: LocalDate? = nil, at time: Date, id: UUID = UUID()) -> BlockRecord {
        BlockRecord(id: id, date: date ?? monday, title: title, startMinutes: 9 * 60, endMinutes: 10 * 60,
                    category: .work, note: "", createdAt: time, updatedAt: time)
    }

    private func page(_ date: LocalDate, priorities: [String] = [], brainDump: String = "", tasks: [TaskItem] = [], at time: Date) -> PageRecord {
        PageRecord(date: date, priorities: priorities, brainDump: brainDump, tasks: tasks, createdAt: time, updatedAt: time)
    }

    /// Two devices that already hold the same planner and know it.
    private func pair(_ doc: BackupDocument) throws -> (Peer, Peer) {
        var a = Peer("aaaa"), b = Peer("bbbb")
        a.doc = doc
        b.pull(try a.publish(at: t(1)), at: t(2))
        a.pull(try b.publish(at: t(3)), at: t(4))
        return (a, b)
    }

    private func planner(blocks: [BlockRecord] = [], pages: [PageRecord] = []) -> BackupDocument {
        BackupDocument(exportedAt: t(0), timeZone: "UTC", pages: pages, weeks: [], blocks: blocks, rules: [], overrides: [])
    }

    // MARK: Format

    @Test func stampsAndFilesRoundTrip() throws {
        let stamp = SyncStamp(ms: 1_764_842_400_123, device: "3fa9c2d41b07", seq: 57)
        let data = try JSONEncoder().encode([stamp])
        #expect(String(decoding: data, as: UTF8.self) == "[\"1764842400123.3fa9c2d41b07.57\"]")
        #expect(try JSONDecoder().decode([SyncStamp].self, from: data) == [stamp])
        #expect(SyncStamp(ms: 5, device: "a", seq: 9) < SyncStamp(ms: 6, device: "a", seq: 1))
        #expect(SyncStamp(ms: 5, device: "a", seq: 9) < SyncStamp(ms: 5, device: "b", seq: 1))

        #expect(SyncDocument.isSyncFile(SyncDocument.fileName(deviceID: "3fa9c2d41b07")))
        // Never mistaken for a partner's desk, and a partner's desk is never a sync file.
        #expect(!SharedDeskFile.isSharedFile(URL(fileURLWithPath: "/x/" + SyncDocument.fileName(deviceID: "3fa9c2d41b07"))))
        #expect(!SyncDocument.isSyncFile("louis-david.desk.json"))
        #expect(throws: (any Error).self) { try SyncDocument.decode(Data("{\"app\":\"Desk\"}".utf8)) }
    }

    @Test func aPlannerSurvivesTheTripThroughRegisters() throws {
        let rule = RuleRecord(id: UUID(), title: "Gym", category: .fitness, note: "", startMinutes: 420, endMinutes: 480,
                              weekdays: WeekdaySet([.monday, .wednesday]), effectiveStart: monday, effectiveEnd: nil,
                              createdAt: t(1.25), updatedAt: t(2.5))
        let override = OverrideRecord(id: UUID(), ruleID: rule.id, originalDate: monday, isCancelled: true, date: nil, title: nil,
                                      startMinutes: nil, endMinutes: nil, category: nil, note: nil, updatedAt: t(3))
        let orphan = OverrideRecord(id: UUID(), ruleID: UUID(), originalDate: monday, isCancelled: true, date: nil, title: nil,
                                    startMinutes: nil, endMinutes: nil, category: nil, note: nil, updatedAt: t(3))
        let folder = FolderRecord(id: UUID(), name: "Clients", sortOrder: 0, createdAt: t(1), updatedAt: t(1))
        let tasks = [TaskItem(text: "one"), TaskItem(text: "two", isDone: true, doneAt: t(5), doneOn: monday.key)]
        let project = ProjectRecord(id: UUID(), folderID: folder.id, title: "Launch", notes: "notes", tasks: tasks,
                                    sortOrder: 2, createdAt: t(1), updatedAt: t(6))
        let week = WeekRecord(weekStart: monday, intentions: ["Rest"], brainDump: "week", tasks: tasks, carriedFrom: nil,
                              review: WeekReview(answers: ["wins": "shipped"], energy: 4, updatedAt: t(7)), updatedAt: t(7))
        var a = Peer("aaaa")
        a.doc = BackupDocument(exportedAt: t(0), timeZone: "UTC",
                               pages: [page(monday, priorities: ["Ship"], brainDump: "dump", tasks: tasks, at: t(4))],
                               weeks: [week], blocks: [block("Lunch", at: t(1.125))], rules: [rule], overrides: [override, orphan],
                               folders: [folder], projects: [project])
        let file = try a.publish(at: t(10))

        var b = Peer("bbbb")
        b.pull(file, at: t(11))
        #expect(b.doc.blocks == a.doc.blocks)   // to the fraction of a second
        #expect(b.doc.rules == [rule])
        #expect(b.doc.overrides == [override])  // the override of a routine that does not exist is left out
        #expect(b.doc.folders == [folder])
        #expect(b.doc.weeks.first?.review == week.review)
        #expect(b.doc.weeks.first?.tasks == tasks)
        #expect(b.doc.pages.first?.priorities == ["Ship"])
        #expect(b.doc.pages.first?.tasks == tasks)
        let p = try #require(b.doc.projects.first)
        #expect(p.id == project.id && p.folderID == folder.id && p.title == "Launch" && p.notes == "notes")
        #expect(p.tasks == tasks && p.sortOrder == 2 && p.createdAt == project.createdAt)

        #expect(b.replica.stamps[SyncKey.override(rule: orphan.ruleID, original: monday)] == nil)
        // What was pulled is what would be published: nothing further changes.
        let changedAgain = b.replica.absorb(b.doc, now: t(12))
        #expect(!changedAgain)
        #expect(SyncReplica(try b.publish(at: t(12))).values == b.replica.values)
        // Merging the same file again is a no-op.
        let mergedAgain = b.replica.merge(SyncReplica(file))
        #expect(!mergedAgain)
    }

    // MARK: Concurrent edits

    @Test func concurrentEditsOfOneBlockKeepTheLaterOne() throws {
        let gym = block("Gym", at: t(0))
        var (a, b) = try pair(planner(blocks: [gym]))

        a.doc.blocks[0].title = "Gym (Mac)"
        a.doc.blocks[0].updatedAt = t(10)
        b.doc.blocks[0].title = "Gym (phone)"
        b.doc.blocks[0].updatedAt = t(20)
        let fa = try a.publish(at: t(30)), fb = try b.publish(at: t(30))
        a.pull(fb, at: t(31))
        b.pull(fa, at: t(31))

        #expect(a.block(gym.id)?.title == "Gym (phone)")
        #expect(a.doc.blocks == b.doc.blocks)
    }

    @Test func aStalePhoneCheckingATaskDoesNotUndoTheMacsTyping() throws {
        let call = TaskItem(text: "Call the bank")
        var (mac, phone) = try pair(planner(pages: [page(monday, brainDump: "morning", tasks: [call], at: t(0))]))

        // The Mac types and adds a task; the phone, which has not caught up, checks one off.
        let invoice = TaskItem(text: "Send invoice")
        mac.doc.pages[0].brainDump = "morning\nplan the launch"
        mac.doc.pages[0].priorities = ["Ship sync"]
        mac.doc.pages[0].tasks.append(invoice)
        mac.doc.pages[0].updatedAt = t(100)
        phone.doc.pages[0].tasks[0].isDone = true
        phone.doc.pages[0].tasks[0].doneAt = t(200)
        phone.doc.pages[0].updatedAt = t(200)

        let fm = try mac.publish(at: t(300)), fp = try phone.publish(at: t(300))
        mac.pull(fp, at: t(301))
        phone.pull(fm, at: t(301))

        for device in [mac, phone] {
            let p = try #require(device.page(monday))
            #expect(p.brainDump == "morning\nplan the launch")
            #expect(p.priorities == ["Ship sync"])
            #expect(p.tasks.map(\.text) == ["Call the bank", "Send invoice"])
            #expect(p.tasks.first?.isDone == true)
            #expect(p.tasks.last?.isDone == false)
        }
    }

    @Test func twoDevicesTickingDifferentHabitsOnTheSameDayKeepBoth() throws {
        let meds = HabitRecord(text: "Meds", sortOrder: 0, startsOn: monday, createdAt: t(0))
        let walk = HabitRecord(text: "Walk", sortOrder: 1, startsOn: monday, createdAt: t(0))
        var start = planner()
        start.habits = [meds, walk]
        var (mac, phone) = try pair(start)

        func tick(_ habit: HabitRecord, on peer: inout Peer, at time: Date) {
            let checks = peer.page(tuesday)?.habits ?? []
            let after = DailyChecklist.toggling(habit.id, on: tuesday, habits: peer.doc.habits, checks: checks, now: time)
            if let i = peer.doc.pages.firstIndex(where: { $0.date == tuesday }) {
                peer.doc.pages[i].habits = after
            } else {
                peer.doc.pages.append(page(tuesday, at: time))
                peer.doc.pages[peer.doc.pages.count - 1].habits = after
            }
        }
        // Neither has seen the other's tick; the phone also renames one.
        tick(meds, on: &mac, at: t(100))
        tick(walk, on: &phone, at: t(110))
        phone.doc.habits[1].text = "Walk 30 min"
        phone.doc.habits[1].updatedAt = t(110)

        let fm = try mac.publish(at: t(200)), fp = try phone.publish(at: t(200))
        mac.pull(fp, at: t(201))
        phone.pull(fm, at: t(201))

        for device in [mac, phone] {
            let checks = try #require(device.page(tuesday)).habits
            #expect(Set(checks.map(\.id)) == [meds.id, walk.id])
            #expect(device.doc.habits.map(\.text) == ["Meds", "Walk 30 min"])
        }
        #expect(mac.doc.hasSameContent(as: phone.doc))

        // An untick travels as a deletion.
        tick(meds, on: &mac, at: t(300))
        phone.pull(try mac.publish(at: t(400)), at: t(401))
        #expect(phone.page(tuesday)?.habits.map(\.id) == [walk.id])
    }

    @Test func textEditedOnBothDevicesKeepsBothSides() throws {
        var (a, b) = try pair(planner(pages: [page(monday, brainDump: "groceries", at: t(0))]))
        a.doc.pages[0].brainDump = "groceries\nbook dentist"
        a.doc.pages[0].updatedAt = t(10)
        b.doc.pages[0].brainDump = "groceries\nrenew passport"
        b.doc.pages[0].updatedAt = t(20)
        let fa = try a.publish(at: t(30)), fb = try b.publish(at: t(30))
        a.pull(fb, at: t(31))
        b.pull(fa, at: t(31))
        #expect(a.page(monday)?.brainDump == "groceries\nrenew passport\nbook dentist")
        #expect(b.page(monday)?.brainDump == a.page(monday)?.brainDump)

        // Each made the combined text on its own; exchanging again settles on one stamp and nothing more.
        let fa2 = try a.publish(at: t(40)), fb2 = try b.publish(at: t(40))
        a.pull(fb2, at: t(41))
        b.pull(fa2, at: t(41))
        #expect(a.replica.stamps == b.replica.stamps)
        #expect(a.page(monday)?.brainDump == "groceries\nrenew passport\nbook dentist")
    }

    // MARK: Deletions

    @Test func deleteVersusEditKeepsWhicheverCameLater() throws {
        let gym = block("Gym", at: t(0))

        // Deleted first, edited later on a device that had not heard: the edit stands.
        var (a, b) = try pair(planner(blocks: [gym]))
        a.doc.blocks = []
        var fa = try a.publish(at: t(10))
        b.doc.blocks[0].title = "Gym, legs"
        b.doc.blocks[0].updatedAt = t(20)
        var fb = try b.publish(at: t(21))
        a.pull(fb, at: t(30))
        b.pull(fa, at: t(30))
        #expect(a.block(gym.id)?.title == "Gym, legs")
        #expect(b.block(gym.id)?.title == "Gym, legs")

        // Edited first, deleted later: it is gone on both.
        (a, b) = try pair(planner(blocks: [gym]))
        b.doc.blocks[0].title = "Gym, legs"
        b.doc.blocks[0].updatedAt = t(10)
        fb = try b.publish(at: t(11))
        a.doc.blocks = []
        fa = try a.publish(at: t(20))
        a.pull(fb, at: t(30))
        b.pull(fa, at: t(30))
        #expect(a.doc.blocks.isEmpty)
        #expect(b.doc.blocks.isEmpty)
    }

    @Test func aDeletedBlockDoesNotComeBack() throws {
        let gym = block("Gym", at: t(0)), lunch = block("Lunch", at: t(0))
        var (a, b) = try pair(planner(blocks: [gym, lunch]))

        a.doc.blocks.removeAll { $0.id == gym.id }
        let fa = try a.publish(at: t(10))
        // B still has it in its own file, and A reads that file before B has heard of the deletion.
        let staleB = try b.publish(at: t(11))
        a.pull(staleB, at: t(12))
        #expect(a.block(gym.id) == nil)

        b.pull(fa, at: t(13))
        #expect(b.block(gym.id) == nil)
        #expect(b.block(lunch.id) != nil)
        a.pull(try b.publish(at: t(14)), at: t(15))
        #expect(a.doc.blocks.map(\.id) == [lunch.id])
        // The deletion is remembered as a stamp with no record.
        #expect(a.replica.stamps[SyncKey.block(gym.id)] != nil)
        #expect(a.replica.values[SyncKey.block(gym.id)] == nil)
    }

    @Test func clearingAPageAndRemovingATaskTravel() throws {
        let keep = TaskItem(text: "keep"), drop = TaskItem(text: "drop")
        var (a, b) = try pair(planner(pages: [page(monday, brainDump: "x", tasks: [keep, drop], at: t(0)),
                                              page(tuesday, brainDump: "to clear", at: t(0))]))
        a.doc.pages[0].tasks.removeAll { $0.id == drop.id }
        a.doc.pages[0].updatedAt = t(10)
        a.doc.pages.removeAll { $0.date == tuesday }   // emptied: the store prunes blank pages
        b.pull(try a.publish(at: t(20)), at: t(21))
        #expect(b.page(monday)?.tasks == [keep])
        #expect(b.page(tuesday) == nil)
    }

    @Test func deletionsAreForgottenAfterAWhileWithoutComingBack() throws {
        let gym = block("Gym", at: t(0))
        var (a, b) = try pair(planner(blocks: [gym]))
        let staleB = try b.publish(at: t(5))   // B goes away with the block still in its file

        a.doc.blocks = []
        _ = try a.publish(at: t(10))
        let later = t(10 + SyncReplica.tombstoneLifetime + 86_400)
        let prunedEarly = a.replica.prune(now: t(10 + 86_400))
        let prunedLater = a.replica.prune(now: later)
        #expect(!prunedEarly)
        #expect(prunedLater)
        #expect(a.replica.stamps[SyncKey.block(gym.id)] == nil)

        // B's old file still holds the block, but A has already seen that write: it stays deleted.
        a.pull(staleB, at: later)
        #expect(a.doc.blocks.isEmpty)
    }

    // MARK: First sync

    @Test func firstSyncMergesTwoDifferentPlanners() throws {
        var mac = Peer("aaaa"), phone = Peer("bbbb")
        let macTask = TaskItem(text: "Review PR"), phoneTask = TaskItem(text: "Buy stamps")
        let deepWork = block("Deep work", at: t(-5000)), run = block("Run", on: tuesday, at: t(-4000))
        mac.doc = planner(blocks: [deepWork],
                          pages: [page(monday, priorities: ["Ship"], brainDump: "call mom\nbuy milk", tasks: [macTask], at: t(-300)),
                                  page(tuesday, brainDump: "mac only", at: t(-200))])
        phone.doc = planner(blocks: [run],
                            pages: [page(monday, priorities: ["Run"], brainDump: "buy milk\nfix bike", tasks: [phoneTask], at: t(-100))])

        let fm = try mac.publish(at: t(0)), fp = try phone.publish(at: t(0))
        mac.pull(fp, at: t(1))
        phone.pull(fm, at: t(1))

        for device in [mac, phone] {
            #expect(Set(device.doc.blocks.map(\.id)) == [deepWork.id, run.id])
            #expect(device.page(tuesday)?.brainDump == "mac only")
            let p = try #require(device.page(monday))
            // The phone's page is the more recent: its text leads, the Mac's own lines follow.
            #expect(p.brainDump == "buy milk\nfix bike\ncall mom")
            #expect(p.priorities == ["Run", "Ship"])
            #expect(p.tasks.map(\.text) == ["Buy stamps", "Review PR"])
        }
        // One more exchange and they agree on every stamp too.
        let fm2 = try mac.publish(at: t(2)), fp2 = try phone.publish(at: t(2))
        mac.pull(fp2, at: t(3))
        phone.pull(fm2, at: t(3))
        #expect(mac.replica.stamps == phone.replica.stamps)
        #expect(mac.doc.hasSameContent(as: phone.doc))
        #expect(mac.replica.mergedWith == ["bbbb"])
    }

    // MARK: Clocks

    @Test func anEditMadeAfterSeeingTheOtherWinsWhateverTheClocksSay() throws {
        let gym = block("Gym", at: t(0))
        var (mac, phone) = try pair(planner(blocks: [gym]))
        let hourBehind: TimeInterval = -3600

        mac.doc.blocks[0].title = "Gym at 7"
        mac.doc.blocks[0].updatedAt = t(1000)
        phone.pull(try mac.publish(at: t(1001)), at: t(1002 + hourBehind))
        #expect(phone.block(gym.id)?.title == "Gym at 7")

        // The phone's clock is an hour slow, so its edit carries an older time.
        phone.doc.blocks[0].title = "Gym at 8"
        phone.doc.blocks[0].updatedAt = t(1010 + hourBehind)
        mac.pull(try phone.publish(at: t(1011 + hourBehind)), at: t(1012))
        #expect(mac.block(gym.id)?.title == "Gym at 8")

        // Same for a deletion made by the slow clock after seeing a later-stamped edit.
        mac.doc.blocks[0].title = "Gym at 9"
        mac.doc.blocks[0].updatedAt = t(2000)
        phone.pull(try mac.publish(at: t(2001)), at: t(2002 + hourBehind))
        phone.doc.blocks = []
        mac.pull(try phone.publish(at: t(2003 + hourBehind)), at: t(2004))
        #expect(mac.doc.blocks.isEmpty)
    }

    @Test func clockSkewOnlyDecidesEditsThatDidNotKnowOfEachOther() throws {
        let gym = block("Gym", at: t(0))
        var (mac, phone) = try pair(planner(blocks: [gym]))
        // The phone edits later in real time, but its clock is a day behind: the Mac's
        // edit carries the later time and both devices settle on it.
        mac.doc.blocks[0].title = "Mac"
        mac.doc.blocks[0].updatedAt = t(100)
        phone.doc.blocks[0].title = "Phone"
        phone.doc.blocks[0].updatedAt = t(200 - 86_400)
        let fm = try mac.publish(at: t(300)), fp = try phone.publish(at: t(300 - 86_400))
        mac.pull(fp, at: t(301))
        phone.pull(fm, at: t(301 - 86_400))
        #expect(mac.block(gym.id)?.title == "Mac")
        #expect(phone.block(gym.id)?.title == "Mac")
    }

    // MARK: More than two

    @Test func threeDevicesSettleOnTheSamePlanner() throws {
        let gym = block("Gym", at: t(0)), lunch = block("Lunch", at: t(0))
        var a = Peer("aaaa"), b = Peer("bbbb"), c = Peer("cccc")
        a.doc = planner(blocks: [gym, lunch], pages: [page(monday, brainDump: "start", at: t(0))])
        let first = try a.publish(at: t(1))
        b.pull(first, at: t(2))
        c.pull(first, at: t(2))

        // Each changes something different without hearing from the others.
        let walk = block("Walk", on: tuesday, at: t(10))
        a.doc.blocks.append(walk)
        b.doc.blocks.removeAll { $0.id == lunch.id }
        c.doc.pages[0].brainDump = "start\nfrom the third device"
        c.doc.pages[0].updatedAt = t(12)
        c.doc.blocks[c.doc.blocks.firstIndex { $0.id == lunch.id }!].title = "Long lunch"   // edited at t(0): older than B's deletion

        // The files only travel along a chain: A → B → C, then back C → B → A.
        b.pull(try a.publish(at: t(20)), at: t(21))
        c.pull(try b.publish(at: t(22)), at: t(23))
        b.pull(try c.publish(at: t(24)), at: t(25))
        a.pull(try b.publish(at: t(26)), at: t(27))

        for device in [a, b, c] {
            #expect(Set(device.doc.blocks.map(\.id)) == [gym.id, walk.id])   // B's deletion reached A and C through B
            #expect(device.page(monday)?.brainDump == "start\nfrom the third device")
        }
        // A never read C's file, yet knows C's changes and that C exists.
        #expect(a.replica.seen["cccc"] != nil)

        // Any further order of reading changes nothing.
        let fa = try a.publish(at: t(30)), fb = try b.publish(at: t(30)), fc = try c.publish(at: t(30))
        a.pull(fc, fb, at: t(31))
        b.pull(fa, fc, at: t(31))
        c.pull(fb, fa, at: t(31))
        #expect(a.doc.hasSameContent(as: b.doc) && b.doc.hasSameContent(as: c.doc))
        #expect(a.replica.stamps == b.replica.stamps && b.replica.stamps == c.replica.stamps)
    }

    // MARK: Records that lean on others

    @Test func twoOverridesOfOneOccurrenceBecomeOne() throws {
        let rule = RuleRecord(id: UUID(), title: "Gym", category: .fitness, note: "", startMinutes: 420, endMinutes: 480,
                              weekdays: .everyDay, effectiveStart: monday, effectiveEnd: nil, createdAt: t(0), updatedAt: t(0))
        var doc = planner()
        doc.rules = [rule]
        var (a, b) = try pair(doc)
        func override(_ title: String, at time: Date) -> OverrideRecord {
            OverrideRecord(id: UUID(), ruleID: rule.id, originalDate: tuesday, isCancelled: false, date: nil, title: title,
                           startMinutes: nil, endMinutes: nil, category: nil, note: nil, updatedAt: time)
        }
        a.doc.overrides = [override("Gym (short)", at: t(10))]
        b.doc.overrides = [override("Gym (long)", at: t(20))]
        let fa = try a.publish(at: t(30)), fb = try b.publish(at: t(30))
        a.pull(fb, at: t(31))
        b.pull(fa, at: t(31))
        #expect(a.doc.overrides.map(\.title) == ["Gym (long)"])
        #expect(a.doc.overrides == b.doc.overrides)

        // Deleting the routine takes its overrides with it, even one edited elsewhere meanwhile.
        a.doc.rules = []
        a.doc.overrides = []
        b.doc.overrides[0].title = "Gym (longer)"
        b.doc.overrides[0].updatedAt = t(35)
        let fa2 = try a.publish(at: t(40)), fb2 = try b.publish(at: t(40))
        a.pull(fb2, at: t(41))
        b.pull(fa2, at: t(41))
        #expect(a.doc.rules.isEmpty && a.doc.overrides.isEmpty)
        #expect(b.doc.rules.isEmpty && b.doc.overrides.isEmpty)
    }

    @Test func aProjectMovedIntoAFolderDeletedElsewhereLandsAtTheTopLevel() throws {
        let folder = FolderRecord(id: UUID(), name: "Clients", sortOrder: 0, createdAt: t(0), updatedAt: t(0))
        let project = ProjectRecord(id: UUID(), folderID: nil, title: "Launch", notes: "", tasks: [], sortOrder: 0,
                                    createdAt: t(0), updatedAt: t(0))
        var doc = planner()
        doc.folders = [folder]
        doc.projects = [project]
        var (a, b) = try pair(doc)

        a.doc.folders = []
        b.doc.projects[0].folderID = folder.id
        b.doc.projects[0].notes = "typed on B"
        b.doc.projects[0].updatedAt = t(10)
        let fa = try a.publish(at: t(20)), fb = try b.publish(at: t(20))
        a.pull(fb, at: t(21))
        b.pull(fa, at: t(21))
        for device in [a, b] {
            #expect(device.doc.folders.isEmpty)
            #expect(device.doc.projects.first?.folderID == nil)
            #expect(device.doc.projects.first?.notes == "typed on B")
        }
    }
}
