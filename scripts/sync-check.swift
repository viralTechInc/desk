// One step of scripts/sync-check.sh: opens a planner file on disk, makes one change (or
// none), syncs once through the given folder and prints the day's blocks.
//
//   sync-check <device name> <planner dir> <sync folder> add <title> <hour>
//   sync-check <device name> <planner dir> <sync folder> rename <title> <new title>
//   sync-check <device name> <planner dir> <sync folder> delete <title>
//   sync-check <device name> <planner dir> <sync folder> sync
//
// It is compiled together with the code the two apps share (Desk/Domain, Desk/Persistence):
// the same store, folder service and merge engine, with no app around them.

import Foundation
import SwiftData

@main
@MainActor
enum SyncCheck {
    /// The day the steps work on; SYNC_CHECK_DAY=yyyy-mm-dd picks another.
    static let day: LocalDate = {
        let parts = (ProcessInfo.processInfo.environment["SYNC_CHECK_DAY"] ?? "").split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? LocalDate(year: parts[0], month: parts[1], day: parts[2]) : LocalDate(year: 2026, month: 12, day: 7)
    }()

    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count >= 4 else { fail("usage: sync-check <name> <planner dir> <sync folder> add|rename|delete|sync …") }
        let name = args[0]
        let home = URL(fileURLWithPath: args[1], isDirectory: true)
        let folder = URL(fileURLWithPath: args[2], isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let storeURL = home.appendingPathComponent("Desk.store")
        let schema = Schema(DeskSchema.models)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: storeURL)])
        let store = PlannerStore(container: container)

        // Its own, empty preferences: nothing here reads or writes the real app's.
        let suite = "desk.sync-check.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fail("no defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let sync = DeviceSync(store: store, defaults: defaults,
                              stateURL: DeviceSync.stateURL(besideStore: storeURL),
                              backupsURL: DeviceSync.backupsURL(besideStore: storeURL),
                              folderOverride: folder, defaultName: name, watches: false)

        func block(_ title: String) -> EventOccurrence {
            guard let found = store.occurrences(on: day).first(where: { $0.title == title }) else {
                fail("\(name) has no block “\(title)”")
            }
            return found
        }

        switch (args[3], args.count) {
        case ("add", 6):
            guard let hour = Int(args[5]) else { fail("hour?") }
            store.createBlock(BlockDraft(title: args[4], date: day, startMinutes: hour * 60, endMinutes: hour * 60 + 60))
        case ("rename", 6):
            let found = block(args[4])
            var draft = BlockDraft(from: found)
            draft.title = args[5]
            store.update(found, with: draft, scope: .thisOccurrence)
        case ("delete", 5):
            store.delete(block(args[4]), scope: .thisOccurrence)
        case ("sync", 4):
            break
        default:
            fail("unknown step: \(args.dropFirst(3).joined(separator: " "))")
        }

        store.flush()
        sync.syncBlocking()
        store.flush()
        if let problem = sync.lastError { fail("\(name): \(problem)") }
        if let backup = sync.lastBackup { FileHandle.standardError.write(Data("  (\(name) saved “\(backup.lastPathComponent)” first)\n".utf8)) }
        print(store.occurrences(on: day).map(\.title).sorted().joined(separator: " | "))
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
