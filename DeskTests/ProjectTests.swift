import Testing
import Foundation
@testable import Desk

@Suite("Projects", .serialized)
@MainActor
struct ProjectTests {
    let cal = TestSupport.calendar()

    @Test func createEditAndReopen() throws {
        let store = try TestSupport.store()
        #expect(store.isEmpty)
        let folder = try #require(store.createFolder(named: "  Clients "))
        #expect(folder.name == "Clients")
        let project = try #require(store.createProject(title: "Website", in: folder.id))
        #expect(!store.isEmpty)

        let editor = try #require(store.projectEditor(for: project.id))
        editor.title = "Website redesign"
        editor.notes = "Launch in March.\n\tBudget TBD"
        editor.tasks.addTask("Write the brief")
        editor.tasks.addTask("")  // blank lines never reach the store
        store.flush()

        let reopened = PlannerStore(container: store.container, calendar: cal)
        let saved = try #require(reopened.projectRecord(project.id))
        #expect(saved.title == "Website redesign")
        #expect(saved.notes == "Launch in March.\n\tBudget TBD")
        #expect(saved.tasks.map(\.text) == ["Write the brief"])
        #expect(saved.folderID == folder.id)
        #expect(reopened.folderRecords().map(\.name) == ["Clients"])
        #expect(reopened.projectRecords(in: folder.id).map(\.id) == [project.id])
        #expect(reopened.projectRecords(in: nil).isEmpty)
        #expect(reopened.projectEditor(for: project.id)?.displayTitle == "Website redesign")
    }

    @Test func untitledAndEmptyNamesGetPlaceholders() throws {
        let store = try TestSupport.store()
        let project = try #require(store.createProject())
        #expect(project.title == "")
        #expect(project.displayTitle == "Untitled project")
        #expect(store.projectEditor(for: project.id)?.isUntitled == true)
        let folder = try #require(store.createFolder(named: "   "))
        #expect(folder.name == "Untitled folder")
        // Renaming to nothing is ignored rather than producing a nameless folder.
        store.renameFolder(folder.id, to: " ")
        #expect(store.folderRecord(folder.id)?.name == "Untitled folder")
    }

    @Test func orderFollowsCreationAndMovesGoLast() throws {
        let store = try TestSupport.store()
        let a = try #require(store.createProject(title: "A"))
        let b = try #require(store.createProject(title: "B"))
        let folder = try #require(store.createFolder(named: "Work"))
        let c = try #require(store.createProject(title: "C", in: folder.id))
        #expect(store.projectRecords(in: nil).map(\.title) == ["A", "B"])
        #expect(store.projectRecords(in: folder.id).map(\.title) == ["C"])

        store.moveProject(a.id, to: folder.id)
        #expect(store.projectRecords(in: nil).map(\.id) == [b.id])
        #expect(store.projectRecords(in: folder.id).map(\.id) == [c.id, a.id])

        // Moving into a folder that doesn't exist does nothing.
        store.moveProject(b.id, to: UUID())
        #expect(store.projectRecord(b.id)?.folderID == nil)

        store.undoManager.undo()
        #expect(store.projectRecords(in: nil).map(\.id) == [a.id, b.id])
        #expect(store.projectRecords(in: folder.id).map(\.id) == [c.id])
        store.undoManager.redo()
        #expect(store.projectRecords(in: folder.id).map(\.id) == [c.id, a.id])
    }

    @Test func deleteProjectIsUndoableWithItsText() throws {
        let store = try TestSupport.store()
        let project = try #require(store.createProject(title: "Keep me"))
        let editor = try #require(store.projectEditor(for: project.id))
        editor.notes = "important"
        editor.tasks.addTask("do it")
        store.flush()

        store.deleteProject(project.id)
        #expect(store.projectRecord(project.id) == nil)
        #expect(store.projectEditor(for: project.id) == nil)
        #expect(store.isEmpty)

        store.undoManager.undo()
        let back = try #require(store.projectRecord(project.id))
        #expect(back.title == "Keep me")
        #expect(back.notes == "important")
        #expect(back.tasks.map(\.text) == ["do it"])
        // A fresh editor reads the restored text.
        #expect(store.projectEditor(for: project.id)?.notes == "important")

        store.undoManager.redo()
        #expect(store.projectRecord(project.id) == nil)
        store.undoManager.undo()
        store.undoManager.undo() // undo create
        #expect(store.projectRecord(project.id) == nil)
    }

    @Test func deleteFolderKeepsItsProjects() throws {
        let store = try TestSupport.store()
        let loose = try #require(store.createProject(title: "Loose"))
        let folder = try #require(store.createFolder(named: "Clients"))
        let p1 = try #require(store.createProject(title: "One", in: folder.id))
        let p2 = try #require(store.createProject(title: "Two", in: folder.id))

        store.deleteFolder(folder.id)
        #expect(store.folderRecords().isEmpty)
        #expect(store.projectRecords(in: nil).map(\.id) == [loose.id, p1.id, p2.id])
        #expect(store.projectCount == 3)

        store.undoManager.undo()
        #expect(store.folderRecords().map(\.id) == [folder.id])
        #expect(store.projectRecords(in: folder.id).map(\.id) == [p1.id, p2.id])
        #expect(store.projectRecords(in: nil).map(\.id) == [loose.id])

        store.undoManager.redo()
        #expect(store.folderRecords().isEmpty)
        #expect(store.projectRecords(in: nil).count == 3)
    }

    @Test func undoOfAMoveKeepsTypingDoneSince() throws {
        let store = try TestSupport.store()
        let folder = try #require(store.createFolder(named: "Work"))
        let project = try #require(store.createProject(title: "Draft"))
        let editor = try #require(store.projectEditor(for: project.id))

        store.moveProject(project.id, to: folder.id)
        editor.title = "Draft, renamed after the move"
        editor.notes = "typed later"
        store.undoManager.undo()

        let record = try #require(store.projectRecord(project.id))
        #expect(record.folderID == nil)
        #expect(record.title == "Draft, renamed after the move")
        #expect(record.notes == "typed later")
        #expect(editor.title == "Draft, renamed after the move")
        #expect(store.projectEditor(for: project.id) === editor)
    }

    @Test func renameFolderIsUndoable() throws {
        let store = try TestSupport.store()
        let folder = try #require(store.createFolder(named: "Clinets"))
        store.renameFolder(folder.id, to: "Clients")
        #expect(store.folderRecord(folder.id)?.name == "Clients")
        store.undoManager.undo()
        #expect(store.folderRecord(folder.id)?.name == "Clinets")
        store.undoManager.redo()
        #expect(store.folderRecord(folder.id)?.name == "Clients")
        store.undoManager.undo()
        store.undoManager.undo() // undo create
        #expect(store.folderRecords().isEmpty)
    }

    @Test func backupCarriesProjectsAndOldBackupsStillLoad() throws {
        let store = try TestSupport.store()
        let folder = try #require(store.createFolder(named: "Home"))
        let project = try #require(store.createProject(title: "Garden", in: folder.id))
        store.projectEditor(for: project.id)?.tasks.addTask("Order seeds")
        store.editor(for: TestSupport.d(2026, 11, 2)).brainDump = "page text"
        store.flush()

        let data = try store.exportBackup()
        let doc = try PlannerStore.decodeBackup(data)
        #expect(doc.folders.map(\.name) == ["Home"])
        #expect(doc.projects.map(\.title) == ["Garden"])
        #expect(doc.projects.first?.tasks.map(\.text) == ["Order seeds"])
        #expect(doc.summary.contains("1 project"))

        // Import into a fresh store replaces everything, projects included.
        let other = try TestSupport.store()
        other.createProject(title: "Will be replaced")
        try other.importBackup(doc)
        #expect(other.projectRecords(in: folder.id).map(\.title) == ["Garden"])
        #expect(other.projectCount == 1)
        #expect(other.pageRecord(for: TestSupport.d(2026, 11, 2))?.brainDump == "page text")

        // A backup written before projects existed has neither key.
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["folders"] = nil
        json["projects"] = nil
        let old = try PlannerStore.decodeBackup(try JSONSerialization.data(withJSONObject: json))
        #expect(old.folders.isEmpty && old.projects.isEmpty)
        #expect(old.pages.count == 1)
        #expect(!old.summary.contains("project"))
    }

    @Test func projectsNeverLeaveWithTheSharedFile() throws {
        let folderURL = FileManager.default.temporaryDirectory.appendingPathComponent("desk-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folderURL) }
        let name = "desk.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)

        let store = try TestSupport.store()
        let folder = try #require(store.createFolder(named: "Private"))
        store.createProject(title: "Secret plan", in: folder.id)
        store.editor(for: TestSupport.d(2026, 11, 2)).brainDump = "shared note"
        store.flush()

        let sharing = SharingService(store: store, defaults: defaults, folderOverride: folderURL)
        sharing.displayName = "Louis"
        sharing.publishNow()
        let file = try BackupDocument.decoder().decode(SharedDeskFile.self, from: Data(contentsOf: folderURL.appendingPathComponent("louis.desk.json")))
        #expect(file.document.projects.isEmpty)
        #expect(file.document.folders.isEmpty)
        #expect(file.document.pages.first?.brainDump == "shared note")
        // The store itself still has them.
        #expect(store.projectCount == 1)
    }
}
