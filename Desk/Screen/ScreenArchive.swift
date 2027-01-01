import Foundation

/// The days on disk, one JSON file each, in "Screen Recap" beside the planner. Never in the
/// planner's database, its backups, the sync folder or a partner's file, and left out of Time Machine.
struct ScreenArchive: Sendable {
    let root: URL

    private func file(_ date: LocalDate) -> URL { root.appendingPathComponent("\(date.isoString).json") }

    func day(_ date: LocalDate) -> ScreenDay? {
        guard let data = try? Data(contentsOf: file(date)) else { return nil }
        return try? JSONDecoder().decode(ScreenDay.self, from: data)
    }

    func save(_ day: ScreenDay) throws {
        if !FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var folder = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
        try JSONEncoder().encode(day).write(to: file(day.date), options: .atomic)
    }

    func delete(_ date: LocalDate) { try? FileManager.default.removeItem(at: file(date)) }
    func deleteAll() { try? FileManager.default.removeItem(at: root) }

    /// Every day there is a file for, oldest first.
    func dates() -> [LocalDate] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { LocalDate(isoString: String($0.dropLast(5))) }.sorted()
    }

    /// Forgets titles and words of days before `date`; their times and recaps stay.
    func forgetDetails(before date: LocalDate) {
        for old in dates() where old < date {
            guard var day = day(old), day.hasDetails else { continue }
            day.forgetDetails()
            try? save(day)
        }
    }
}
