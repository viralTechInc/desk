import Testing
import Foundation
@testable import Desk

/// Two (or more) planners syncing through a plain temporary folder: the store, the folder
/// service and the merge engine together.
@Suite("Device sync", .serialized)
@MainActor
struct DeviceSyncTests {
    let monday = TestSupport.d(2026, 11, 2)

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval = 60) { lock.withLock { value += seconds } }
    }

    /// One device: its planner, its sync, and where its sync keeps its own files.
    struct Rig {
        let store: PlannerStore
        let sync: DeviceSync
        let state: URL
        let backups: URL
    }

    private func tempFolder(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("desk-sync-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func defaults() -> UserDefaults {
        let name = "desk.tests.sync.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func sync(_ name: String, store: PlannerStore, folder: URL, clock: Clock, state: URL, backups: URL) -> DeviceSync {
        DeviceSync(store: store, defaults: defaults(), stateURL: state, backupsURL: backups, folderOverride: folder,
                   defaultName: name, watches: false, now: { clock.now })
    }

    private func rig(_ name: String, folder: URL, clock: Clock) throws -> Rig {
        let store = PlannerStore(container: try DeskSchema.container(inMemory: true), calendar: TestSupport.calendar(), now: { clock.now })
        let home = try tempFolder(name)
        let state = home.appendingPathComponent("Desk.sync-state.json"), backups = home.appendingPathComponent("Sync Backups")
        return Rig(store: store, sync: sync(name, store: store, folder: folder, clock: clock, state: state, backups: backups),
                   state: state, backups: backups)
    }

    private func titles(_ store: PlannerStore, on date: LocalDate) -> [String] {
        store.occurrences(on: date).map(\.title)
    }

    /// Lets every device read what the others wrote, twice over, as the folder settles.
    private func settle(_ rigs: Rig..., clock: Clock) {
        for _ in 0..<2 {
            for rig in rigs {
                clock.advance(1)
                rig.sync.syncBlocking()
            }
        }
    }

    @Test func anEditAndADeletionTravelThroughTheFolder() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let mac = try rig("Mac", folder: folder, clock: clock), phone = try rig("iPhone", folder: folder, clock: clock)

        mac.store.createBlock(BlockDraft(title: "Gym", date: monday, startMinutes: 7 * 60, endMinutes: 8 * 60, category: .fitness))
        mac.store.createBlock(BlockDraft(title: "Lunch", date: monday, startMinutes: 12 * 60, endMinutes: 13 * 60, category: .personal))
        mac.store.createBlock(BlockDraft(title: "Standup", date: monday, startMinutes: 9 * 60, endMinutes: 9 * 60 + 15,
                                         category: .work, weekdays: .weekdays))
        mac.store.editor(for: monday).brainDump = "call mom"
        mac.store.editor(for: monday).tasks.addTask("Send invoice")
        mac.store.createProject(title: "Launch")
        settle(mac, phone, clock: clock)

        #expect(titles(phone.store, on: monday) == ["Gym", "Standup", "Lunch"])
        #expect(phone.store.pageRecord(for: monday)?.brainDump == "call mom")
        #expect(phone.store.pageRecord(for: monday)?.tasks.map(\.text) == ["Send invoice"])
        #expect(phone.store.projectRecords(in: nil).map(\.title) == ["Launch"])
        #expect(mac.sync.devices.map(\.name) == ["iPhone"])
        #expect(phone.sync.devices.map(\.name) == ["Mac"])
        // Each device keeps exactly one file there.
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter(SyncDocument.isSyncFile)
        #expect(Set(files) == [mac.sync.ownFileName, phone.sync.ownFileName])

        // The phone renames a block, deletes another, skips one standup and checks the task off.
        clock.advance()
        let onPhone = phone.store.occurrences(on: monday)
        var draft = BlockDraft(from: try #require(onPhone.first { $0.title == "Gym" }))
        draft.title = "Gym, legs"
        phone.store.update(onPhone.first { $0.title == "Gym" }!, with: draft, scope: .thisOccurrence)
        phone.store.delete(onPhone.first { $0.title == "Lunch" }!, scope: .thisOccurrence)
        phone.store.delete(onPhone.first { $0.title == "Standup" }!, scope: .thisOccurrence)
        let task = try #require(phone.store.editor(for: monday).tasks.first)
        phone.store.editor(for: monday).tasks.toggle(id: task.id, on: monday, now: clock.now)
        settle(phone, mac, clock: clock)

        #expect(titles(mac.store, on: monday) == ["Gym, legs"])
        #expect(titles(mac.store, on: TestSupport.d(2026, 11, 3)) == ["Standup"])   // only Monday's was skipped
        #expect(mac.store.pageRecord(for: monday)?.tasks.first?.isDone == true)
        #expect(mac.store.pageRecord(for: monday)?.brainDump == "call mom")
        #expect(mac.store.syncDocument().hasSameContent(as: phone.store.syncDocument()))
        #expect(mac.sync.lastError == nil && phone.sync.lastError == nil)

        // Nothing left to say: another round writes nothing.
        let before = try Data(contentsOf: folder.appendingPathComponent(mac.sync.ownFileName))
        settle(mac, phone, clock: clock)
        #expect(try Data(contentsOf: folder.appendingPathComponent(mac.sync.ownFileName)) == before)
    }

    @Test func theFirstMergeKeepsBothPlannersAndSavesABackupFirst() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let mac = try rig("Mac", folder: folder, clock: clock), phone = try rig("iPhone", folder: folder, clock: clock)

        mac.store.createBlock(BlockDraft(title: "Deep work", date: monday, startMinutes: 9 * 60, endMinutes: 11 * 60))
        mac.store.editor(for: monday).brainDump = "written on the Mac"
        mac.store.editor(for: monday).tasks.addTask("Mac task")
        clock.advance()
        phone.store.createBlock(BlockDraft(title: "Run", date: monday, startMinutes: 18 * 60, endMinutes: 19 * 60, category: .fitness))
        phone.store.editor(for: monday).brainDump = "written on the phone"
        phone.store.editor(for: monday).tasks.addTask("Phone task")
        let phoneBefore = phone.store.backupDocument()

        mac.sync.syncBlocking()       // alone in the folder: nothing to merge, no backup
        #expect(mac.sync.lastBackup == nil)
        clock.advance()
        phone.sync.syncBlocking()     // meets the Mac
        settle(mac, phone, clock: clock)

        for store in [mac.store, phone.store] {
            #expect(titles(store, on: monday) == ["Deep work", "Run"])
            let page = try #require(store.pageRecord(for: monday))
            #expect(page.brainDump == "written on the phone\nwritten on the Mac")
            #expect(Set(page.tasks.map(\.text)) == ["Mac task", "Phone task"])
        }

        // The phone's planner as it was, saved beside its store and copied into the folder.
        let backup = try #require(phone.sync.lastBackup)
        let saved = try PlannerStore.decodeBackup(try Data(contentsOf: backup))
        #expect(saved.blocks.map(\.title) == ["Run"])
        #expect(saved.pages.first?.brainDump == "written on the phone")
        #expect(saved.pages.first?.tasks == phoneBefore.pages.first?.tasks)
        let copies = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Backups").path)
        #expect(copies.count == 2)   // one per device, each before its own first merge
        #expect(mac.sync.lastBackup != nil)
    }

    @Test func aPageBeingEditedFollowsWithoutLosingWhatIsTyped() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let mac = try rig("Mac", folder: folder, clock: clock), phone = try rig("iPhone", folder: folder, clock: clock)
        let macPage = mac.store.editor(for: monday)
        macPage.tasks.addTask("Call the bank")
        macPage.brainDump = "morning"
        settle(mac, phone, clock: clock)

        // The Mac keeps typing; the phone, behind, checks the task off and adds one.
        clock.advance()
        macPage.brainDump = "morning\nplan the launch"
        macPage.setPriority("Ship sync", at: 0)
        clock.advance()
        let phonePage = phone.store.editor(for: monday)
        phonePage.tasks.toggle(id: phonePage.tasks[0].id, on: monday, now: clock.now)
        phonePage.tasks.addTask("Buy stamps")
        settle(phone, mac, clock: clock)

        // The Mac's open editor shows the phone's changes, with its own typing intact.
        #expect(macPage.brainDump == "morning\nplan the launch")
        #expect(macPage.priorities.first == "Ship sync")
        #expect(macPage.tasks.map(\.text) == ["Call the bank", "Buy stamps"])
        #expect(macPage.tasks.first?.isDone == true)
        #expect(phonePage.brainDump == "morning\nplan the launch")
        #expect(phone.store.pageRecord(for: monday)?.priorities == ["Ship sync"])

        // Clearing the page on the phone empties it on the Mac, editor included.
        clock.advance()
        phonePage.brainDump = ""
        phonePage.tasks = []
        phonePage.setPriority("", at: 0)
        settle(phone, mac, clock: clock)
        #expect(mac.store.pageRecord(for: monday) == nil)
        #expect(macPage.isBlank)
    }

    @Test func undoingADeletionBringsTheBlockBackEverywhere() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let mac = try rig("Mac", folder: folder, clock: clock), phone = try rig("iPhone", folder: folder, clock: clock)
        mac.store.createBlock(BlockDraft(title: "Gym", date: monday, startMinutes: 7 * 60, endMinutes: 8 * 60))
        settle(mac, phone, clock: clock)

        clock.advance()
        mac.store.delete(mac.store.occurrences(on: monday)[0], scope: .thisOccurrence)
        settle(mac, phone, clock: clock)
        #expect(titles(phone.store, on: monday).isEmpty)

        clock.advance()
        mac.store.undoManager.undo()
        settle(mac, phone, clock: clock)
        #expect(titles(mac.store, on: monday) == ["Gym"])
        #expect(titles(phone.store, on: monday) == ["Gym"])
    }

    @Test func aLostPlannerFileDoesNotEmptyTheOtherDevices() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let mac = try rig("Mac", folder: folder, clock: clock), phone = try rig("iPhone", folder: folder, clock: clock)
        for hour in 0..<24 {
            mac.store.createBlock(BlockDraft(title: "Block \(hour)", date: monday, startMinutes: hour * 60, endMinutes: hour * 60 + 30))
        }
        mac.store.editor(for: monday).brainDump = "notes"
        settle(mac, phone, clock: clock)
        #expect(titles(phone.store, on: monday).count == 24)
        let firstIdentity = mac.sync.deviceID

        // The Mac's planner comes back empty (file lost or replaced) while its sync state remembers a full one.
        clock.advance()
        mac.store.deleteAllData()
        mac.store.afterBulkChange()
        settle(mac, phone, clock: clock)

        #expect(titles(phone.store, on: monday).count == 24)     // nothing was passed on as deleted
        #expect(titles(mac.store, on: monday).count == 24)       // and the Mac got its planner back
        #expect(mac.store.pageRecord(for: monday)?.brainDump == "notes")
        #expect(mac.sync.deviceID != firstIdentity)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(SyncDocument.fileName(deviceID: firstIdentity)).path))
    }

    @Test func aRelaunchContinuesWhereSyncLeftOff() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let mac = try rig("Mac", folder: folder, clock: clock), phone = try rig("iPhone", folder: folder, clock: clock)
        mac.store.createBlock(BlockDraft(title: "Gym", date: monday, startMinutes: 7 * 60, endMinutes: 8 * 60))
        mac.store.createBlock(BlockDraft(title: "Lunch", date: monday, startMinutes: 12 * 60, endMinutes: 13 * 60))
        settle(mac, phone, clock: clock)
        let file = folder.appendingPathComponent(mac.sync.ownFileName)
        let published = try SyncDocument.decode(try Data(contentsOf: file))

        // Deleted while the app was closed, as far as sync knows: the next launch notices.
        clock.advance()
        mac.store.delete(mac.store.occurrences(on: monday)[0], scope: .thisOccurrence)
        let relaunched = sync("Mac", store: mac.store, folder: folder, clock: clock, state: mac.state, backups: mac.backups)
        #expect(relaunched.deviceID == mac.sync.deviceID)
        clock.advance()
        relaunched.syncBlocking()
        let after = try SyncDocument.decode(try Data(contentsOf: file))
        // Only the deleted block's stamp moved: nothing else looks edited after a relaunch.
        let moved = after.stamps.filter { published.stamps[$0.key] != $0.value }
        #expect(moved.count == 1)
        clock.advance()
        phone.sync.syncBlocking()
        #expect(titles(phone.store, on: monday) == ["Lunch"])
    }

    @Test func threeDevicesAgree() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let mac = try rig("Mac", folder: folder, clock: clock), phone = try rig("iPhone", folder: folder, clock: clock)
        let other = try rig("MacBook", folder: folder, clock: clock)
        mac.store.createBlock(BlockDraft(title: "Gym", date: monday, startMinutes: 7 * 60, endMinutes: 8 * 60))
        mac.store.createBlock(BlockDraft(title: "Lunch", date: monday, startMinutes: 12 * 60, endMinutes: 13 * 60))
        settle(mac, phone, other, clock: clock)

        clock.advance()
        mac.store.createBlock(BlockDraft(title: "Walk", date: monday, startMinutes: 15 * 60, endMinutes: 16 * 60))
        phone.store.delete(phone.store.occurrences(on: monday).first { $0.title == "Lunch" }!, scope: .thisOccurrence)
        other.store.editor(for: monday).brainDump = "from the third device"
        settle(mac, phone, other, clock: clock)

        for store in [mac.store, phone.store, other.store] {
            #expect(titles(store, on: monday) == ["Gym", "Walk"])
            #expect(store.pageRecord(for: monday)?.brainDump == "from the third device")
        }
        #expect(mac.sync.devices.map(\.name) == ["MacBook", "iPhone"])
    }

    @Test func partnerSharingAndDeviceSyncDoNotSeeEachOthersFiles() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let mac = try rig("Mac", folder: folder, clock: clock), phone = try rig("iPhone", folder: folder, clock: clock)
        mac.store.createBlock(BlockDraft(title: "Gym", date: monday, startMinutes: 7 * 60, endMinutes: 8 * 60))

        // A partner's desk published into the very same folder.
        let partner = try TestSupport.store()
        partner.createBlock(BlockDraft(title: "Hers", date: monday, startMinutes: 10 * 60, endMinutes: 11 * 60))
        let partnerShare = SharingService(store: partner, defaults: defaults(), folderOverride: folder)
        partnerShare.displayName = "Émilie"
        partnerShare.publishNow()
        settle(mac, phone, clock: clock)

        // The partner's blocks were not merged into my planner…
        #expect(titles(mac.store, on: monday) == ["Gym"])
        #expect(titles(phone.store, on: monday) == ["Gym"])
        #expect(mac.sync.devices.map(\.name) == ["iPhone"])
        // …and my devices' sync files do not show up as partners.
        partnerShare.reload()
        #expect(partnerShare.partners.isEmpty)
        let mine = SharingService(store: mac.store, defaults: defaults(), folderOverride: folder)
        mine.reload()
        #expect(mine.partners.map(\.name) == ["Émilie"])
    }

    @Test func turningSyncOffRemovesOnlyThisDevicesFile() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let mac = try rig("Mac", folder: folder, clock: clock), phone = try rig("iPhone", folder: folder, clock: clock)
        mac.store.createBlock(BlockDraft(title: "Gym", date: monday, startMinutes: 7 * 60, endMinutes: 8 * 60))
        settle(mac, phone, clock: clock)
        let macFile = folder.appendingPathComponent(mac.sync.ownFileName), phoneFile = folder.appendingPathComponent(phone.sync.ownFileName)

        mac.sync.stop()
        #expect(!mac.sync.isOn)
        #expect(!FileManager.default.fileExists(atPath: macFile.path))
        #expect(FileManager.default.fileExists(atPath: phoneFile.path))
        // Both keep the planner; the phone does not take the missing file for a deletion.
        clock.advance()
        phone.sync.syncBlocking()
        #expect(titles(phone.store, on: monday) == ["Gym"])
        #expect(titles(mac.store, on: monday) == ["Gym"])
    }

    @Test func syncNeverRunsWhereItIsNotAvailable() throws {
        let folder = try tempFolder("folder"), clock = Clock()
        let store = try TestSupport.store()
        store.createBlock(BlockDraft(title: "Scratch", date: monday, startMinutes: 7 * 60, endMinutes: 8 * 60))
        let off = DeviceSync(store: store, defaults: defaults(), stateURL: nil, backupsURL: nil, folderOverride: folder,
                             defaultName: "Scratch", isAvailable: false, watches: false, now: { clock.now })
        off.syncBlocking()
        off.chooseFolder(folder)
        #expect(!off.isOn && off.folderURL == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
