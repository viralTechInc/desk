import Foundation
import SwiftData

// Persistence models. Deliberately flat: no SwiftData relationships. Rules and their
// overrides are linked by `ruleID`, which keeps undo snapshots, backups and queries simple.
// Dates are stored as integer keys (yyyymmdd) and times as minutes from midnight; see
// `LocalDate` for the policy.

@Model
final class DailyPage {
    @Attribute(.unique) var dateKey: Int
    var priorities: [String]
    var brainDump: String
    /// The brain dump's task list as JSON (`[TaskItem]`); NULL when empty or on rows written
    /// before the column existed. See `tasks`.
    var tasksRaw: String?
    /// What was ticked off on the "Every day" list this day, as JSON (`[HabitCheck]`); NULL
    /// when nothing was. See `DailyChecklist`.
    var habitsRaw: String?
    var createdAt: Date
    var updatedAt: Date

    init(dateKey: Int, priorities: [String] = [], brainDump: String = "", tasks: [TaskItem] = [],
         habits: [HabitCheck] = [], now: Date = Date()) {
        self.dateKey = dateKey
        self.priorities = priorities
        self.brainDump = brainDump
        self.tasksRaw = tasks.storageJSON
        self.habitsRaw = habits.storageJSON
        self.createdAt = now
        self.updatedAt = now
    }

    var date: LocalDate { LocalDate(key: dateKey)! }

    var tasks: [TaskItem] {
        get { [TaskItem].fromStorage(tasksRaw) }
        set { tasksRaw = newValue.storageJSON }
    }

    var habits: [HabitCheck] {
        get { [HabitCheck].fromStorage(habitsRaw) }
        set { habitsRaw = newValue.storageJSON }
    }

    /// A page with no user text is considered empty and may be pruned.
    var isBlank: Bool {
        brainDump.isEmpty && tasksRaw == nil && habitsRaw == nil && priorities.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

@Model
final class WeeklyPage {
    @Attribute(.unique) var weekStartKey: Int
    var intentions: [String]
    /// Freeform notes for the whole week, shown beside the day's brain dump. Stored optional
    /// so rows written before the column existed (NULL) still load; see `brainDump`.
    var brainDumpRaw: String?
    /// The week brain dump's task list as JSON (`[TaskItem]`), NULL when empty.
    var tasksRaw: String?
    /// `weekStartKey` of the earlier week whose brain dump was carried into this one. Set once
    /// the carry-over has happened so clearing the text never brings it back.
    var carriedFromKey: Int?
    /// The end-of-week review as JSON (`WeekReview`), NULL until one is written.
    var reviewRaw: String?
    var updatedAt: Date

    init(weekStartKey: Int, intentions: [String] = [], brainDump: String = "", tasks: [TaskItem] = [],
         carriedFrom: LocalDate? = nil, review: WeekReview? = nil, now: Date = Date()) {
        self.weekStartKey = weekStartKey
        self.intentions = intentions
        self.brainDumpRaw = brainDump.isEmpty ? nil : brainDump
        self.tasksRaw = tasks.storageJSON
        self.carriedFromKey = carriedFrom?.key
        self.reviewRaw = review?.storageJSON
        self.updatedAt = now
    }

    var review: WeekReview? {
        get { WeekReview.fromStorage(reviewRaw) }
        set { reviewRaw = newValue?.storageJSON }
    }

    var brainDump: String {
        get { brainDumpRaw ?? "" }
        set { brainDumpRaw = newValue.isEmpty ? nil : newValue }
    }

    var tasks: [TaskItem] {
        get { [TaskItem].fromStorage(tasksRaw) }
        set { tasksRaw = newValue.storageJSON }
    }

    var isBlank: Bool {
        brainDump.isEmpty && tasksRaw == nil && carriedFromKey == nil && reviewRaw == nil
            && intentions.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

@Model
final class TimeBlock {
    @Attribute(.unique) var id: UUID
    var dateKey: Int
    var title: String
    var startMinutes: Int
    var endMinutes: Int
    var categoryRaw: String
    var note: String
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), dateKey: Int, title: String, startMinutes: Int, endMinutes: Int,
         category: BlockCategory, note: String = "", now: Date = Date()) {
        self.id = id
        self.dateKey = dateKey
        self.title = title
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.categoryRaw = category.rawValue
        self.note = note
        self.createdAt = now
        self.updatedAt = now
    }

    var category: BlockCategory {
        get { BlockCategory(rawValue: categoryRaw) ?? .work }
        set { categoryRaw = newValue.rawValue }
    }
}

@Model
final class RecurrenceRule {
    @Attribute(.unique) var id: UUID
    var title: String
    var categoryRaw: String
    var note: String
    var startMinutes: Int
    var endMinutes: Int
    var weekdayMask: Int
    var effectiveStartKey: Int
    var effectiveEndKey: Int?
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), title: String, category: BlockCategory, note: String = "",
         startMinutes: Int, endMinutes: Int, weekdays: WeekdaySet,
         effectiveStart: LocalDate, effectiveEnd: LocalDate? = nil, now: Date = Date()) {
        self.id = id
        self.title = title
        self.categoryRaw = category.rawValue
        self.note = note
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.weekdayMask = weekdays.mask
        self.effectiveStartKey = effectiveStart.key
        self.effectiveEndKey = effectiveEnd?.key
        self.createdAt = now
        self.updatedAt = now
    }

    var category: BlockCategory {
        get { BlockCategory(rawValue: categoryRaw) ?? .work }
        set { categoryRaw = newValue.rawValue }
    }
    var weekdays: WeekdaySet {
        get { WeekdaySet(mask: weekdayMask) }
        set { weekdayMask = newValue.mask }
    }
}

@Model
final class OccurrenceOverride {
    @Attribute(.unique) var id: UUID
    var ruleID: UUID
    var originalDateKey: Int
    var isCancelled: Bool
    var dateKey: Int?
    var title: String?
    var startMinutes: Int?
    var endMinutes: Int?
    var categoryRaw: String?
    var note: String?
    var updatedAt: Date

    init(id: UUID = UUID(), ruleID: UUID, originalDate: LocalDate, isCancelled: Bool = false,
         date: LocalDate? = nil, title: String? = nil, startMinutes: Int? = nil, endMinutes: Int? = nil,
         category: BlockCategory? = nil, note: String? = nil, now: Date = Date()) {
        self.id = id
        self.ruleID = ruleID
        self.originalDateKey = originalDate.key
        self.isCancelled = isCancelled
        self.dateKey = date?.key
        self.title = title
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.categoryRaw = category?.rawValue
        self.note = note
        self.updatedAt = now
    }

    var category: BlockCategory? {
        get { categoryRaw.flatMap(BlockCategory.init(rawValue:)) }
        set { categoryRaw = newValue?.rawValue }
    }

    /// True when the override changes nothing — such records are deleted on save.
    var isNoOp: Bool {
        !isCancelled && dateKey == nil && title == nil && startMinutes == nil
            && endMinutes == nil && categoryRaw == nil && note == nil
    }
}

/// A folder in the Projects sidebar. Folders are flat (no nesting) and hold projects by
/// `Project.folderID`, never by a relationship, for the same reasons as the rules above.
@Model
final class ProjectFolder {
    @Attribute(.unique) var id: UUID
    var name: String
    /// Position among folders; new folders go last.
    var sortOrder: Int
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), name: String, sortOrder: Int, now: Date = Date()) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
        self.createdAt = now
        self.updatedAt = now
    }
}

/// One project: a title, freeform notes and a task list, optionally inside a folder. Unlike
/// pages, projects have no date and are never pruned when empty — an empty project is a choice.
@Model
final class Project {
    @Attribute(.unique) var id: UUID
    /// The folder it sits in; nil = top level of the sidebar.
    var folderID: UUID?
    var title: String
    var notes: String
    /// The task list as JSON (`[TaskItem]`), NULL when empty.
    var tasksRaw: String?
    /// Position within its folder (or among top-level projects); new projects go last.
    var sortOrder: Int
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), folderID: UUID? = nil, title: String = "", notes: String = "", tasks: [TaskItem] = [],
         sortOrder: Int, now: Date = Date()) {
        self.id = id
        self.folderID = folderID
        self.title = title
        self.notes = notes
        self.tasksRaw = tasks.storageJSON
        self.sortOrder = sortOrder
        self.createdAt = now
        self.updatedAt = now
    }

    var tasks: [TaskItem] {
        get { [TaskItem].fromStorage(tasksRaw) }
        set { tasksRaw = newValue.storageJSON }
    }
}

/// One line of the "Every day" checklist (see `DailyChecklist`). Removing one from the list
/// ends it rather than deleting it, so the days it was on keep it.
@Model
final class DailyHabit {
    @Attribute(.unique) var id: UUID
    var text: String
    var sortOrder: Int
    var startsOnKey: Int
    var endsAfterKey: Int?
    var createdAt: Date
    var updatedAt: Date

    init(record r: HabitRecord) {
        id = r.id
        text = r.text
        sortOrder = r.sortOrder
        startsOnKey = r.startsOn.key
        endsAfterKey = r.endsAfter?.key
        createdAt = r.createdAt
        updatedAt = r.updatedAt
    }

    var record: HabitRecord {
        HabitRecord(id: id, text: text, sortOrder: sortOrder, startsOn: LocalDate(key: startsOnKey)!,
                    endsAfter: endsAfterKey.flatMap(LocalDate.init(key:)), createdAt: createdAt, updatedAt: updatedAt)
    }

    func apply(_ r: HabitRecord) {
        text = r.text; sortOrder = r.sortOrder; startsOnKey = r.startsOn.key; endsAfterKey = r.endsAfter?.key
        createdAt = r.createdAt; updatedAt = r.updatedAt
    }
}

/// The transcript of one recorded meeting. Linked to its calendar event by EventKit's
/// identifier and the day (calendar events themselves are never stored); ad-hoc recordings
/// have no event. Kept out of the partner share.
@Model
final class MeetingNote {
    @Attribute(.unique) var id: UUID
    var dateKey: Int
    var eventIdentifier: String?
    var title: String
    var startedAt: Date
    var endedAt: Date
    var transcript: String
    var createdAt: Date
    /// What the meeting is about, written before it started (nil for older recordings).
    var about: String?
    /// What the AI copilot said during the meeting, and the summary it wrote after; nil when
    /// the meeting was only recorded.
    var copilotNotes: String?
    /// The project this meeting was filed as, in the Projects folder "Meetings".
    var projectID: UUID?

    init(id: UUID = UUID(), dateKey: Int, eventIdentifier: String?, title: String, startedAt: Date, endedAt: Date,
         transcript: String, about: String? = nil, copilotNotes: String? = nil, projectID: UUID? = nil, now: Date = Date()) {
        self.id = id
        self.dateKey = dateKey
        self.eventIdentifier = eventIdentifier
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.transcript = transcript
        self.about = about
        self.copilotNotes = copilotNotes
        self.projectID = projectID
        self.createdAt = now
    }
}

enum DeskSchema {
    static let models: [any PersistentModel.Type] = [
        DailyPage.self, WeeklyPage.self, TimeBlock.self, RecurrenceRule.self, OccurrenceOverride.self,
        ProjectFolder.self, Project.self, MeetingNote.self, DailyHabit.self,
    ]

    /// Bumped whenever the backup/model layout changes.
    static let backupVersion = 1

    /// True when a developer override points Desk at a throwaway planner. Such a run must
    /// never join the owner's device sync or write to the folder shared with a partner.
    static var isScratchStore: Bool {
        let env = ProcessInfo.processInfo.environment
        return !(env["DESK_SCRATCH_STORE"] ?? "").isEmpty || !(env["DESK_STORE_PATH"] ?? "").isEmpty
    }

    /// True when the app was launched only to host unit tests. It then opens a planner that may
    /// well be empty, under the same preferences as the owner's Desk.
    static var isHostingTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Default on-disk location: ~/Library/Application Support/Desk/Desk.store
    /// (inside the app's sandbox container when sandboxed).
    static func storeURL() throws -> URL {
        // Developer overrides so test runs never touch the real planner.
        // DESK_SCRATCH_STORE=<name> → a throwaway store in the app's own temp directory
        // (works from sandboxed UI test runners); DESK_STORE_PATH=<path> → an explicit file.
        if let name = ProcessInfo.processInfo.environment["DESK_SCRATCH_STORE"], !name.isEmpty {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("scratch-\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("Desk.store")
        }
        if let override = ProcessInfo.processInfo.environment["DESK_STORE_PATH"], !override.isEmpty {
            let url = URL(fileURLWithPath: override)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return url
        }
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("Desk", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("Desk.store")
    }

    static func container(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema(models)
        let config: ModelConfiguration
        if inMemory {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            config = ModelConfiguration(schema: schema, url: try storeURL())
        }
        return try ModelContainer(for: schema, configurations: [config])
    }
}
