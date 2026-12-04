import Foundation
import Observation

/// Another Desk as last read from the shared folder: the file a Mac writes there
/// (`<name>.desk.json`, see `SharedDeskFile` in the Mac app). Read-only by construction.
struct PartnerSnapshot: Identifiable, Sendable {
    let id: String
    let name: String
    let updatedAt: Date
    let document: BackupDocument

    var initials: String {
        let letters = DeskFormat.initials(name)
        return letters.isEmpty ? "?" : letters
    }

    var possessive: String { name.hasSuffix("s") ? "\(name)’" : "\(name)’s" }

    func page(for date: LocalDate) -> PageRecord? {
        document.pages.first { $0.date == date }
    }

    /// Their blocks and routines, expanded exactly as their own Desk shows them.
    func occurrences(in range: ClosedRange<LocalDate>, calendar: DeskCalendar) -> [EventOccurrence] {
        RecurrenceEngine.occurrences(
            in: range,
            rules: document.rules.map { r in
                RuleInput(id: r.id, title: r.title, category: r.category, note: r.note, startMinutes: r.startMinutes,
                          endMinutes: r.endMinutes, weekdays: r.weekdays, effectiveStart: r.effectiveStart, effectiveEnd: r.effectiveEnd)
            },
            overrides: document.overrides.map { o in
                OverrideInput(ruleID: o.ruleID, originalDate: o.originalDate, isCancelled: o.isCancelled, date: o.date,
                              title: o.title, startMinutes: o.startMinutes, endMinutes: o.endMinutes, category: o.category, note: o.note)
            },
            singles: document.blocks.map { b in
                SingleBlockInput(id: b.id, date: b.date, title: b.title, category: b.category, note: b.note,
                                 startMinutes: b.startMinutes, endMinutes: b.endMinutes)
            },
            calendar: calendar)
    }
}

/// The part of a shared desk file the phone reads. The Mac's file also carries calendar
/// events (`events`); they are ignored here for now.
private struct SharedDeskEnvelope: Decodable {
    var installID: String
    var name: String
    var updatedAt: Date
    var document: BackupDocument
}

/// Reads the desks other people (or your own Mac) publish into a shared folder, typically one
/// in iCloud Drive. The phone never writes there: a Desk only ever writes its own file, and
/// the phone has none yet, so nothing it does can change anyone's planner.
@MainActor
@Observable
final class PartnerLink {
    private(set) var desks: [PartnerSnapshot] = []
    private(set) var folderName: String?
    private(set) var lastError: String?

    /// Whose desk the switcher's second avatar opens.
    var selectedID: String? {
        didSet { defaults.set(selectedID, forKey: Keys.selected) }
    }

    /// The owner's name, for the first avatar's initials.
    var myName: String {
        didSet { defaults.set(myName, forKey: Keys.name) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var folderURL: URL?

    private enum Keys {
        static let bookmark = "sharing.folderBookmark"
        static let name = "sharing.displayName"
        static let selected = "sharing.selectedPartner"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        myName = defaults.string(forKey: Keys.name) ?? ""
        selectedID = defaults.string(forKey: Keys.selected)
        restoreFolder()
    }

    /// For previews and the demo launch: a link that already has desks and touches no files.
    init(demo desks: [PartnerSnapshot], myName: String) {
        defaults = UserDefaults(suiteName: "ca.viraltech.desk.demo") ?? .standard
        self.myName = myName
        self.desks = desks
        selectedID = desks.first?.id
        folderName = "Demo"
    }

    var partner: PartnerSnapshot? {
        desks.first { $0.id == selectedID } ?? desks.first
    }

    var myInitials: String {
        let letters = DeskFormat.initials(myName)
        return letters.isEmpty ? "ME" : letters
    }

    var isConnected: Bool { folderName != nil }

    // MARK: Folder

    /// Remembers the folder picked in the Files sheet and reads it.
    func connect(to url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults.set(data, forKey: Keys.bookmark)
            folderURL = url
            folderName = url.lastPathComponent
            lastError = nil
            reload()
        } catch {
            lastError = "Couldn’t keep access to that folder: \(error.localizedDescription)"
        }
    }

    func disconnect() {
        defaults.removeObject(forKey: Keys.bookmark)
        folderURL = nil
        folderName = nil
        desks = []
        lastError = nil
    }

    private func restoreFolder() {
        guard let data = defaults.data(forKey: Keys.bookmark) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            defaults.removeObject(forKey: Keys.bookmark)
            return
        }
        folderURL = url
        folderName = url.lastPathComponent
        if stale {
            let scoped = url.startAccessingSecurityScopedResource()
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                defaults.set(fresh, forKey: Keys.bookmark)
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        reload()
    }

    // MARK: Reading

    /// Re-reads every desk file in the folder. Cheap (a few small JSON files), so it runs
    /// whenever the app comes forward and on pull-to-refresh in the sharing sheet.
    func reload() {
        guard let folderURL else { return }
        let scoped = folderURL.startAccessingSecurityScopedResource()
        defer { if scoped { folderURL.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        var found: [String: PartnerSnapshot] = [:]
        var failure: String?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folderURL, options: [], error: &coordinationError) { folder in
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
                failure = "Couldn’t read the shared folder."
                return
            }
            for url in items {
                let name = url.lastPathComponent
                // iCloud placeholders for files not downloaded yet: ".<name>.desk.json.icloud".
                if name.hasPrefix("."), name.hasSuffix(".icloud") {
                    try? fm.startDownloadingUbiquitousItem(at: url)
                    continue
                }
                guard name.hasSuffix(".desk.json"), !name.hasPrefix(".") else { continue }
                guard let data = try? Data(contentsOf: url),
                      let file = try? BackupDocument.decoder().decode(SharedDeskEnvelope.self, from: data) else { continue }
                let trimmed = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let desk = PartnerSnapshot(id: file.installID, name: trimmed.isEmpty ? "Partner" : trimmed,
                                           updatedAt: file.updatedAt, document: file.document)
                // The newest file per installation wins (a renamed desk leaves its old file behind).
                if let existing = found[desk.id], existing.updatedAt >= desk.updatedAt { continue }
                found[desk.id] = desk
            }
        }
        if let coordinationError { failure = coordinationError.localizedDescription }
        lastError = failure
        if failure == nil {
            desks = found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }
}
