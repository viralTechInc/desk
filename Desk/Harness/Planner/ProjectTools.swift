import Foundation

/// Tools over Desk's Projects (folders of projects, each with notes and tasks), through the
/// same `PlannerStore` the Mac and iPhone apps edit, so changes show at once, sync, and can be
/// undone with ⌘Z. Folders here are flat, as in the app.
///
/// Lives apart from the provider-neutral harness because it needs the app's store; the
/// desk-agent command line leaves it out.
enum ProjectTools {
    static func all(store: PlannerStore) -> [any HarnessTool] {
        [overview(store), readProject(store), createFolder(store), createProject(store), addNotes(store), addTasks(store), moveProject(store)]
    }

    @MainActor
    static func folder(named name: String, in store: PlannerStore) -> FolderRecord? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = UUID(uuidString: wanted), let f = store.folderRecord(id) { return f }
        return store.folderRecords().first { $0.name.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    @MainActor
    static func project(_ key: String, in store: PlannerStore) throws -> ProjectRecord {
        let wanted = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = UUID(uuidString: wanted), let p = store.projectRecord(id) { return p }
        let all = ([nil] + store.folderRecords().map { Optional($0.id) }).flatMap { store.projectRecords(in: $0) }
        let matches = all.filter { $0.displayTitle.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        guard matches.count == 1, let match = matches.first else {
            throw ToolFailure(matches.isEmpty ? "No project called “\(wanted)”. projects_overview lists them." : "Several projects are called “\(wanted)”; use its id.")
        }
        return match
    }

    static func summary(_ p: ProjectRecord) -> JSONValue {
        ["id": .string(p.id.uuidString), "title": .string(p.displayTitle),
         "open_tasks": .number(Double(p.tasks.filter { !$0.isDone }.count)), "notes_chars": .number(Double(p.notes.count))]
    }

    static func overview(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: "projects_overview",
                     description: "List Desk's project folders and the projects in each (id, title, open tasks, how long the notes are).",
                     effect: .read, schema: ToolSchema.object([])) { _ in
            await MainActor.run { () -> ToolOutput in
                var folders: [JSONValue] = store.folderRecords().map { f in
                    ["id": .string(f.id.uuidString), "name": .string(f.name), "projects": .array(store.projectRecords(in: f.id).map(summary))]
                }
                folders.insert(["name": "(top level)", "projects": .array(store.projectRecords(in: nil).map(summary))], at: 0)
                return .json(["folders": .array(folders)])
            }
        }
    }

    static func readProject(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: "projects_read",
                     description: "Read one project: its notes and tasks.",
                     effect: .read,
                     schema: ToolSchema.object([.string("project", "The project's id or exact title.", required: true)])) { args in
            let key = try args.require("project")
            return try await MainActor.run { () throws -> ToolOutput in
                let p = try project(key, in: store)
                let tasks: [JSONValue] = p.tasks.map { ["text": .string($0.text), "done": .bool($0.isDone)] }
                return .json(["id": .string(p.id.uuidString), "title": .string(p.displayTitle), "notes": .string(p.notes), "tasks": .array(tasks)])
            }
        }
    }

    static func createFolder(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: "projects_create_folder",
                     description: "Make a project folder in Desk's Projects (if one with that name exists, it is reused).",
                     effect: .write,
                     schema: ToolSchema.object([.string("name", "The folder's name.", required: true)])) { args in
            let name = try args.require("name")
            return try await MainActor.run { () throws -> ToolOutput in
                if let existing = folder(named: name, in: store) { return ToolOutput("The folder “\(existing.name)” already exists (id \(existing.id.uuidString)).") }
                guard let f = store.createFolder(named: name) else { throw ToolFailure("The folder could not be made.") }
                return ToolOutput("Made the folder “\(f.name)” (id \(f.id.uuidString)).")
            }
        }
    }

    static func createProject(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: "projects_create",
                     description: "Make a project in Desk, optionally in a folder (made if missing), with starting notes and tasks.",
                     effect: .write,
                     schema: ToolSchema.object([
                        .string("title", "The project's title.", required: true),
                        .string("folder", "Folder name or id; leave out for the top level."),
                        .string("notes", "Starting notes (Markdown-ish plain text)."),
                        .strings("tasks", "Starting tasks, one line each."),
                     ])) { args in
            let title = try args.require("title")
            let folderName = args.string("folder")
            let notes = args.string("notes") ?? ""
            let tasks = args.strings("tasks") ?? []
            return try await MainActor.run { () throws -> ToolOutput in
                var folderID: UUID?
                if let folderName, !folderName.trimmingCharacters(in: .whitespaces).isEmpty {
                    folderID = (folder(named: folderName, in: store) ?? store.createFolder(named: folderName))?.id
                }
                guard let p = store.createProject(title: title, in: folderID) else { throw ToolFailure("The project could not be made.") }
                if !notes.isEmpty { store.setProjectNotes(notes, for: p.id) }
                if !tasks.isEmpty { store.setProjectTasks(tasks.map { TaskItem(text: $0) }, for: p.id) }
                return ToolOutput("Made the project “\(p.displayTitle)” (id \(p.id.uuidString)).")
            }
        }
    }

    static func addNotes(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: "projects_add_notes",
                     description: "Add text to the end of a project's notes (nothing already there is changed).",
                     effect: .write,
                     schema: ToolSchema.object([
                        .string("project", "The project's id or exact title.", required: true),
                        .string("text", "The text to add.", required: true),
                     ])) { args in
            let key = try args.require("project")
            let text = try args.require("text")
            return try await MainActor.run { () throws -> ToolOutput in
                let p = try project(key, in: store)
                let joined = p.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : p.notes + (p.notes.hasSuffix("\n") ? "\n" : "\n\n") + text
                store.setProjectNotes(joined, for: p.id)
                return ToolOutput("Added to the notes of “\(p.displayTitle)”.")
            }
        }
    }

    static func addTasks(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: "projects_add_tasks",
                     description: "Add tasks to the end of a project's task list.",
                     effect: .write,
                     schema: ToolSchema.object([
                        .string("project", "The project's id or exact title.", required: true),
                        .strings("tasks", "The tasks, one line each.", required: true),
                     ])) { args in
            let key = try args.require("project")
            let lines = (args.strings("tasks") ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !lines.isEmpty else { throw ToolFailure("“tasks” is required.") }
            return try await MainActor.run { () throws -> ToolOutput in
                let p = try project(key, in: store)
                store.setProjectTasks(p.tasks + lines.map { TaskItem(text: $0) }, for: p.id)
                return ToolOutput("Added \(lines.count) task\(lines.count == 1 ? "" : "s") to “\(p.displayTitle)”.")
            }
        }
    }

    static func moveProject(_ store: PlannerStore) -> FunctionTool {
        FunctionTool(name: "projects_move",
                     description: "Move a project into a folder (made if missing), or to the top level with an empty folder.",
                     effect: .write,
                     schema: ToolSchema.object([
                        .string("project", "The project's id or exact title.", required: true),
                        .string("folder", "Folder name or id; empty for the top level.", required: true),
                     ])) { args in
            let key = try args.require("project")
            let folderName = (args.string("folder") ?? "").trimmingCharacters(in: .whitespaces)
            return try await MainActor.run { () throws -> ToolOutput in
                let p = try project(key, in: store)
                let target = folderName.isEmpty ? nil : (folder(named: folderName, in: store) ?? store.createFolder(named: folderName))
                store.moveProject(p.id, to: target?.id)
                return ToolOutput("Moved “\(p.displayTitle)” to \(target.map { "“\($0.name)”" } ?? "the top level").")
            }
        }
    }
}
