import Foundation

// Plain Codable value records mirroring the persistence models. They serve two purposes:
// undo snapshots (restore exact prior state) and the JSON backup format.

struct PageRecord: Codable, Hashable, Sendable {
    var date: LocalDate
    var priorities: [String]
    var brainDump: String
    var tasks: [TaskItem]
    /// What was ticked off on the "Every day" list that day.
    var habits: [HabitCheck]
    var createdAt: Date
    var updatedAt: Date

    init(date: LocalDate, priorities: [String], brainDump: String, tasks: [TaskItem] = [], habits: [HabitCheck] = [],
         createdAt: Date, updatedAt: Date) {
        self.date = date
        self.priorities = priorities
        self.brainDump = brainDump
        self.tasks = tasks
        self.habits = habits
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // Backups written before task lists / the "Every day" list existed have no `tasks` / `habits` key.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(LocalDate.self, forKey: .date)
        priorities = try c.decode([String].self, forKey: .priorities)
        brainDump = try c.decode(String.self, forKey: .brainDump)
        tasks = try c.decodeIfPresent([TaskItem].self, forKey: .tasks) ?? []
        habits = try c.decodeIfPresent([HabitCheck].self, forKey: .habits) ?? []
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}

struct WeekRecord: Codable, Hashable, Sendable {
    var weekStart: LocalDate
    var intentions: [String]
    var brainDump: String
    var tasks: [TaskItem]
    /// The earlier week whose brain dump was carried into this one, once that has happened.
    var carriedFrom: LocalDate?
    /// The end-of-week review written about this week.
    var review: WeekReview?
    var updatedAt: Date

    init(weekStart: LocalDate, intentions: [String], brainDump: String = "", tasks: [TaskItem] = [],
         carriedFrom: LocalDate? = nil, review: WeekReview? = nil, updatedAt: Date) {
        self.weekStart = weekStart
        self.intentions = intentions
        self.brainDump = brainDump
        self.tasks = tasks
        self.carriedFrom = carriedFrom
        self.review = review
        self.updatedAt = updatedAt
    }

    // Backups written before the week brain dump / task list / carry-over existed lack those keys.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weekStart = try c.decode(LocalDate.self, forKey: .weekStart)
        intentions = try c.decode([String].self, forKey: .intentions)
        brainDump = try c.decodeIfPresent(String.self, forKey: .brainDump) ?? ""
        tasks = try c.decodeIfPresent([TaskItem].self, forKey: .tasks) ?? []
        carriedFrom = try c.decodeIfPresent(LocalDate.self, forKey: .carriedFrom)
        review = try c.decodeIfPresent(WeekReview.self, forKey: .review)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}

struct BlockRecord: Codable, Hashable, Sendable {
    var id: UUID
    var date: LocalDate
    var title: String
    var startMinutes: Int
    var endMinutes: Int
    var category: BlockCategory
    var note: String
    var createdAt: Date
    var updatedAt: Date
}

struct RuleRecord: Codable, Hashable, Sendable {
    var id: UUID
    var title: String
    var category: BlockCategory
    var note: String
    var startMinutes: Int
    var endMinutes: Int
    var weekdays: WeekdaySet
    var effectiveStart: LocalDate
    var effectiveEnd: LocalDate?
    var createdAt: Date
    var updatedAt: Date
}

struct OverrideRecord: Codable, Hashable, Sendable {
    var id: UUID
    var ruleID: UUID
    var originalDate: LocalDate
    var isCancelled: Bool
    var date: LocalDate?
    var title: String?
    var startMinutes: Int?
    var endMinutes: Int?
    var category: BlockCategory?
    var note: String?
    var updatedAt: Date
}

struct FolderRecord: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var name: String
    var sortOrder: Int
    var createdAt: Date
    var updatedAt: Date
}

struct ProjectRecord: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var folderID: UUID?
    var title: String
    var notes: String
    var tasks: [TaskItem]
    var sortOrder: Int
    var createdAt: Date
    var updatedAt: Date

    /// "Untitled project" stands in for an empty title wherever the project is listed.
    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Untitled project" : t
    }
}

/// Everything Desk stores, as one document.
struct MeetingRecord: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var date: LocalDate
    var eventIdentifier: String?
    var title: String
    var startedAt: Date
    var endedAt: Date
    var transcript: String
    var createdAt: Date
    /// What the meeting is about, written before it started.
    var about: String?
    /// The AI copilot's notes (absent when the meeting was only recorded).
    var copilotNotes: String?
    /// Its page in Projects › Meetings.
    var projectID: UUID?

    var durationMinutes: Int { max(0, Int(endedAt.timeIntervalSince(startedAt) / 60)) }

    /// The page this meeting gets in Projects › Meetings: what it was about, the copilot's
    /// notes, then the transcript.
    var projectNotes: String {
        var parts = ["\(startedAt.formatted(date: .complete, time: .shortened)), \(max(durationMinutes, 1)) min"]
        if let about = about?.trimmingCharacters(in: .whitespacesAndNewlines), !about.isEmpty {
            parts.append("About\n\(about)")
        }
        if let notes = copilotNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            parts.append("AI copilot\n\(notes)")
        }
        parts.append("Transcript\n\(transcript)")
        return parts.joined(separator: "\n\n")
    }
}

struct BackupDocument: Codable, Sendable {
    var app = "Desk"
    var version: Int = DeskSchema.backupVersion
    var exportedAt: Date
    var timeZone: String
    var pages: [PageRecord]
    var weeks: [WeekRecord]
    var blocks: [BlockRecord]
    var rules: [RuleRecord]
    var overrides: [OverrideRecord]
    /// Projects and their folders (absent in backups written before projects existed).
    var folders: [FolderRecord] = []
    var projects: [ProjectRecord] = []
    /// Meeting transcripts (absent in backups written before recording existed). Never shared.
    var meetings: [MeetingRecord] = []
    /// The "Every day" list (absent in backups written before it existed).
    var habits: [HabitRecord] = []

    var summary: String {
        var parts: [String] = []
        parts.append("\(pages.count) daily page\(pages.count == 1 ? "" : "s")")
        parts.append("\(blocks.count) block\(blocks.count == 1 ? "" : "s")")
        parts.append("\(rules.count) routine\(rules.count == 1 ? "" : "s")")
        if !projects.isEmpty { parts.append("\(projects.count) project\(projects.count == 1 ? "" : "s")") }
        if !meetings.isEmpty { parts.append("\(meetings.count) meeting transcript\(meetings.count == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

extension BackupDocument {
    // Backups written before projects existed have no `folders` / `projects` keys. Declared in
    // an extension so the memberwise initialiser stays available.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? "Desk"
        version = try c.decode(Int.self, forKey: .version)
        exportedAt = try c.decode(Date.self, forKey: .exportedAt)
        timeZone = try c.decode(String.self, forKey: .timeZone)
        pages = try c.decode([PageRecord].self, forKey: .pages)
        weeks = try c.decode([WeekRecord].self, forKey: .weeks)
        blocks = try c.decode([BlockRecord].self, forKey: .blocks)
        rules = try c.decode([RuleRecord].self, forKey: .rules)
        overrides = try c.decode([OverrideRecord].self, forKey: .overrides)
        folders = try c.decodeIfPresent([FolderRecord].self, forKey: .folders) ?? []
        projects = try c.decodeIfPresent([ProjectRecord].self, forKey: .projects) ?? []
        meetings = try c.decodeIfPresent([MeetingRecord].self, forKey: .meetings) ?? []
        habits = try c.decodeIfPresent([HabitRecord].self, forKey: .habits) ?? []
    }
}

// MARK: - Model ↔ record mapping

extension DailyPage {
    var record: PageRecord {
        PageRecord(date: date, priorities: priorities, brainDump: brainDump, tasks: tasks, habits: habits,
                   createdAt: createdAt, updatedAt: updatedAt)
    }
    convenience init(record r: PageRecord) {
        self.init(dateKey: r.date.key, priorities: r.priorities, brainDump: r.brainDump, tasks: r.tasks, habits: r.habits,
                  now: r.createdAt)
        self.updatedAt = r.updatedAt
    }
}

extension WeeklyPage {
    var record: WeekRecord {
        WeekRecord(weekStart: LocalDate(key: weekStartKey)!, intentions: intentions, brainDump: brainDump, tasks: tasks,
                   carriedFrom: carriedFromKey.flatMap(LocalDate.init(key:)), review: review, updatedAt: updatedAt)
    }
    convenience init(record r: WeekRecord) {
        self.init(weekStartKey: r.weekStart.key, intentions: r.intentions, brainDump: r.brainDump, tasks: r.tasks,
                  carriedFrom: r.carriedFrom, review: r.review, now: r.updatedAt)
    }
}

extension TimeBlock {
    var record: BlockRecord {
        BlockRecord(id: id, date: LocalDate(key: dateKey)!, title: title, startMinutes: startMinutes,
                    endMinutes: endMinutes, category: category, note: note, createdAt: createdAt, updatedAt: updatedAt)
    }
    convenience init(record r: BlockRecord) {
        self.init(id: r.id, dateKey: r.date.key, title: r.title, startMinutes: r.startMinutes,
                  endMinutes: r.endMinutes, category: r.category, note: r.note, now: r.createdAt)
        self.updatedAt = r.updatedAt
    }
    func apply(_ r: BlockRecord) {
        dateKey = r.date.key; title = r.title; startMinutes = r.startMinutes; endMinutes = r.endMinutes
        category = r.category; note = r.note; createdAt = r.createdAt; updatedAt = r.updatedAt
    }
    var input: SingleBlockInput {
        SingleBlockInput(id: id, date: LocalDate(key: dateKey)!, title: title, category: category,
                         note: note, startMinutes: startMinutes, endMinutes: endMinutes)
    }
}

extension RecurrenceRule {
    var record: RuleRecord {
        RuleRecord(id: id, title: title, category: category, note: note, startMinutes: startMinutes,
                   endMinutes: endMinutes, weekdays: weekdays, effectiveStart: LocalDate(key: effectiveStartKey)!,
                   effectiveEnd: effectiveEndKey.flatMap(LocalDate.init(key:)), createdAt: createdAt, updatedAt: updatedAt)
    }
    convenience init(record r: RuleRecord) {
        self.init(id: r.id, title: r.title, category: r.category, note: r.note, startMinutes: r.startMinutes,
                  endMinutes: r.endMinutes, weekdays: r.weekdays, effectiveStart: r.effectiveStart,
                  effectiveEnd: r.effectiveEnd, now: r.createdAt)
        self.updatedAt = r.updatedAt
    }
    func apply(_ r: RuleRecord) {
        title = r.title; category = r.category; note = r.note; startMinutes = r.startMinutes; endMinutes = r.endMinutes
        weekdays = r.weekdays; effectiveStartKey = r.effectiveStart.key; effectiveEndKey = r.effectiveEnd?.key
        createdAt = r.createdAt; updatedAt = r.updatedAt
    }
    var input: RuleInput {
        RuleInput(id: id, title: title, category: category, note: note, startMinutes: startMinutes,
                  endMinutes: endMinutes, weekdays: weekdays, effectiveStart: LocalDate(key: effectiveStartKey)!,
                  effectiveEnd: effectiveEndKey.flatMap(LocalDate.init(key:)))
    }
}

extension OccurrenceOverride {
    var record: OverrideRecord {
        OverrideRecord(id: id, ruleID: ruleID, originalDate: LocalDate(key: originalDateKey)!, isCancelled: isCancelled,
                       date: dateKey.flatMap(LocalDate.init(key:)), title: title, startMinutes: startMinutes,
                       endMinutes: endMinutes, category: category, note: note, updatedAt: updatedAt)
    }
    convenience init(record r: OverrideRecord) {
        self.init(id: r.id, ruleID: r.ruleID, originalDate: r.originalDate, isCancelled: r.isCancelled, date: r.date,
                  title: r.title, startMinutes: r.startMinutes, endMinutes: r.endMinutes, category: r.category,
                  note: r.note, now: r.updatedAt)
    }
    func apply(_ r: OverrideRecord) {
        ruleID = r.ruleID; originalDateKey = r.originalDate.key; isCancelled = r.isCancelled; dateKey = r.date?.key
        title = r.title; startMinutes = r.startMinutes; endMinutes = r.endMinutes; category = r.category
        note = r.note; updatedAt = r.updatedAt
    }
    var input: OverrideInput {
        OverrideInput(ruleID: ruleID, originalDate: LocalDate(key: originalDateKey)!, isCancelled: isCancelled,
                      date: dateKey.flatMap(LocalDate.init(key:)), title: title, startMinutes: startMinutes,
                      endMinutes: endMinutes, category: category, note: note)
    }
}

extension ProjectFolder {
    var record: FolderRecord {
        FolderRecord(id: id, name: name, sortOrder: sortOrder, createdAt: createdAt, updatedAt: updatedAt)
    }
    convenience init(record r: FolderRecord) {
        self.init(id: r.id, name: r.name, sortOrder: r.sortOrder, now: r.createdAt)
        self.updatedAt = r.updatedAt
    }
    func apply(_ r: FolderRecord) {
        name = r.name; sortOrder = r.sortOrder; createdAt = r.createdAt; updatedAt = r.updatedAt
    }
}

extension Project {
    var record: ProjectRecord {
        ProjectRecord(id: id, folderID: folderID, title: title, notes: notes, tasks: tasks, sortOrder: sortOrder,
                      createdAt: createdAt, updatedAt: updatedAt)
    }
    convenience init(record r: ProjectRecord) {
        self.init(id: r.id, folderID: r.folderID, title: r.title, notes: r.notes, tasks: r.tasks, sortOrder: r.sortOrder, now: r.createdAt)
        self.updatedAt = r.updatedAt
    }
    /// Restores where the project sits. Its text is left alone: title, notes and tasks are
    /// edited outside transactions (like notebook pages), so an undo of a move or a folder
    /// deletion must not revert typing done since.
    func applyPlacement(_ r: ProjectRecord) {
        folderID = r.folderID; sortOrder = r.sortOrder; updatedAt = r.updatedAt
    }
}

extension MeetingNote {
    var record: MeetingRecord {
        MeetingRecord(id: id, date: LocalDate(key: dateKey)!, eventIdentifier: eventIdentifier, title: title,
                      startedAt: startedAt, endedAt: endedAt, transcript: transcript, createdAt: createdAt,
                      about: about, copilotNotes: copilotNotes, projectID: projectID)
    }
    convenience init(record r: MeetingRecord) {
        self.init(id: r.id, dateKey: r.date.key, eventIdentifier: r.eventIdentifier, title: r.title, startedAt: r.startedAt,
                  endedAt: r.endedAt, transcript: r.transcript, about: r.about, copilotNotes: r.copilotNotes,
                  projectID: r.projectID, now: r.createdAt)
    }
}
