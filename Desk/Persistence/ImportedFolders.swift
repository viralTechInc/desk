import Foundation

// What a life-data import (Desk/Import) adds to Projects. Kept here, beside the store that
// writes it, so the iPhone app (which shares Persistence) builds without the importer.

/// A project the import will create (or add to): a topic, with its condensed items as notes.
struct PlannedProject: Codable, Hashable, Sendable, Identifiable {
    var id: String { title }
    var title: String
    var notes: String
    var itemIDs: [String]
    /// Pictures copied into Desk's Imported folder for this project (file names there).
    var pictures: [String] = []
}

/// A folder of the Projects sidebar the import will create (or add to).
struct PlannedFolder: Codable, Hashable, Sendable, Identifiable {
    var id: String { name }
    var name: String
    var projects: [PlannedProject]
}
