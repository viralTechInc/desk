import SwiftUI

/// Projects: a sidebar of folders and projects on the left, the open project's title, tasks
/// and notes on the right. A project is a page for one thing you're working on, with no date.
/// Projects are always mine — a partner's shared file never carries them.
struct ProjectsView: View {
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(showsNavigation: false) { ProjectsHeading() }

            HStack(spacing: 0) {
                ProjectSidebar()
                    .frame(width: Theme.sidebarWidth)
                Hairline(vertical: true)
                Group {
                    if let id = appState.selectedProjectID, let editor = store.projectEditor(for: id) {
                        ProjectDetail(editor: editor)
                            .id(id)
                    } else {
                        ProjectsEmptyState()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .id(store.pageGeneration)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, Theme.pageBottom)
        }
        .onChange(of: store.revision, initial: true) { ensureSelection() }
    }

    /// Keeps something open whenever there is anything to open: the selected project while it
    /// exists, else the first one in sidebar order.
    private func ensureSelection() {
        if let id = appState.selectedProjectID, store.projectRecord(id) != nil { return }
        if let first = store.projectRecords(in: nil).first {
            appState.selectedProjectID = first.id
            return
        }
        for folder in store.folderRecords() {
            if let first = store.projectRecords(in: folder.id).first {
                appState.selectedProjectID = first.id
                return
            }
        }
        appState.selectedProjectID = nil
    }
}

struct ProjectsHeading: View {
    @Environment(PlannerStore.self) private var store

    var body: some View {
        let _ = store.revision
        let count = store.projectCount
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("Projects")
                .font(Theme.weekHeading)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("projectsHeading")
            if count > 0 {
                Text("\(count) project\(count == 1 ? "" : "s")")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
            }
        }
    }
}

// MARK: - Sidebar

/// Top-level projects first, then each folder with its projects underneath. Folders collapse
/// (remembered between launches) and rename inline; everything else is in the context menus.
struct ProjectSidebar: View {
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Environment(AppActions.self) private var actions
    @AppStorage("projects.collapsedFolders") private var collapsedRaw = ""
    @State private var showImport = false

    var body: some View {
        let _ = store.revision
        let folders = store.folderRecords()
        let loose = store.projectEditors(in: nil)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                SectionLabel(text: "All projects")
                Spacer(minLength: 8)
                Button { showImport = true } label: { Image(systemName: "square.and.arrow.down") }
                    .buttonStyle(IconButtonStyle())
                    .help("Import life data: Claude and ChatGPT exports, notes, pictures")
                    .accessibilityLabel("Import life data")
                    .accessibilityIdentifier("projects.importLife")
                Button { actions.newFolder() } label: { Image(systemName: "folder.badge.plus") }
                    .buttonStyle(IconButtonStyle())
                    .help("New folder (⌥⌘N)")
                    .accessibilityLabel("New folder")
                    .accessibilityIdentifier("projects.newFolder")
                Button { actions.newProject(in: nil) } label: { Image(systemName: "plus") }
                    .buttonStyle(IconButtonStyle())
                    .help("New project (⇧⌘N)")
                    .accessibilityLabel("New project")
                    .accessibilityIdentifier("projects.newProject")
            }
            .padding(.leading, Theme.padding)
            .padding(.trailing, Theme.padding - 10)
            .padding(.top, Theme.padding - 4)
            .padding(.bottom, 6)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(loose) { editor in
                        row(editor, indented: false, folders: folders)
                    }
                    if !loose.isEmpty && !folders.isEmpty {
                        Hairline(color: Theme.ruledLine).padding(.vertical, 8).padding(.horizontal, 10)
                    }
                    ForEach(folders) { folder in
                        let inside = store.projectEditors(in: folder.id)
                        let collapsed = isCollapsed(folder.id)
                        FolderRow(
                            folder: folder,
                            count: inside.count,
                            collapsed: collapsed,
                            isRenaming: appState.renamingFolderID == folder.id,
                            onToggle: { setCollapsed(!collapsed, folder.id) },
                            onNewProject: { actions.newProject(in: folder.id); setCollapsed(false, folder.id) },
                            onStartRename: { appState.renamingFolderID = folder.id },
                            onRename: { name in
                                appState.renamingFolderID = nil
                                store.renameFolder(folder.id, to: name)
                            },
                            onDelete: { store.deleteFolder(folder.id) })
                        if !collapsed {
                            if inside.isEmpty {
                                Text("No projects yet")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.inkFaint)
                                    .padding(.leading, 28)
                                    .padding(.vertical, 5)
                            }
                            ForEach(inside) { editor in
                                row(editor, indented: true, folders: folders)
                            }
                        }
                    }
                    if loose.isEmpty && folders.isEmpty {
                        Text("Nothing here yet. Add a project with the + above.")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.inkFaint)
                            .padding(.horizontal, 10)
                            .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.automatic)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("projects.sidebar")
        .sheet(isPresented: $showImport) { LifeImportView() }
    }

    private func row(_ editor: ProjectEditor, indented: Bool, folders: [FolderRecord]) -> some View {
        ProjectRow(
            editor: editor,
            indented: indented,
            selected: appState.selectedProjectID == editor.id,
            folders: folders,
            currentFolderID: store.projectRecord(editor.id)?.folderID,
            onSelect: { appState.selectedProjectID = editor.id },
            onMove: { folderID in
                store.moveProject(editor.id, to: folderID)
                if let folderID { setCollapsed(false, folderID) }
            },
            onDelete: { actions.deleteProject(editor.id) })
    }

    // Collapsed folders are remembered as a comma-separated list of IDs.
    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }
    private func isCollapsed(_ id: UUID) -> Bool { collapsed.contains(id.uuidString) }
    private func setCollapsed(_ value: Bool, _ id: UUID) {
        var set = collapsed
        if value { set.insert(id.uuidString) } else { set.remove(id.uuidString) }
        withAnimation(.easeOut(duration: 0.15)) { collapsedRaw = set.sorted().joined(separator: ",") }
    }
}

private struct FolderRow: View {
    let folder: FolderRecord
    let count: Int
    let collapsed: Bool
    let isRenaming: Bool
    let onToggle: () -> Void
    let onNewProject: () -> Void
    let onStartRename: () -> Void
    let onRename: (String) -> Void
    let onDelete: () -> Void

    @State private var draft = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Theme.inkFaint)
                .frame(width: 12)
                .accessibilityHidden(true)
            if isRenaming {
                TextField("", text: $draft, prompt: Text("Folder name").foregroundStyle(Theme.inkFaint))
                    .textFieldStyle(.plain)
                    .font(Theme.bodyMedium)
                    .foregroundStyle(Theme.ink)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { onRename(folder.name) }
                    .onAppear {
                        draft = folder.name
                        focused = true
                    }
                    .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                    .accessibilityLabel("Folder name")
                    .accessibilityIdentifier("folder.rename")
            } else {
                Text(folder.name)
                    .font(Theme.bodyMedium)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                // How many are hidden inside; while open the rows speak for themselves.
                if collapsed && count > 0 {
                    Text("\(count)")
                        .font(Theme.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkFaint)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovering && !isRenaming ? Theme.hairline.opacity(0.5) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { if !isRenaming { onToggle() } }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("New Project in “\(folder.name)”") { onNewProject() }
            Button("Rename Folder") { onStartRename() }
            Divider()
            Button("Delete Folder", role: .destructive) { onDelete() }
        }
        .help(count == 0 ? "" : "\(count) project\(count == 1 ? "" : "s") · right-click for more")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Folder \(folder.name)")
        .accessibilityIdentifier("folder.\(folder.name)")
    }

    private func commit() {
        guard isRenaming else { return }
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        onRename(name.isEmpty ? folder.name : name)
    }
}

private struct ProjectRow: View {
    let editor: ProjectEditor
    let indented: Bool
    let selected: Bool
    let folders: [FolderRecord]
    let currentFolderID: UUID?
    let onSelect: () -> Void
    let onMove: (UUID?) -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                Text(editor.displayTitle)
                    .font(Theme.body)
                    .foregroundStyle(editor.isUntitled ? Theme.inkMuted : Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if editor.openTaskCount > 0 {
                    Text("\(editor.openTaskCount)")
                        .font(Theme.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkFaint)
                        .help("\(editor.openTaskCount) task\(editor.openTaskCount == 1 ? "" : "s") left")
                }
            }
            .padding(.vertical, 6)
            .padding(.leading, indented ? 28 : 10)
            .padding(.trailing, 10)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? Theme.selection : (hovering ? Theme.hairline.opacity(0.5) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Menu("Move to") {
                Button("No folder") { onMove(nil) }
                    .disabled(currentFolderID == nil)
                if !folders.isEmpty { Divider() }
                ForEach(folders) { folder in
                    Button(folder.name) { onMove(folder.id) }
                        .disabled(currentFolderID == folder.id)
                }
            }
            Divider()
            Button("Delete Project", role: .destructive) { onDelete() }
        }
        .accessibilityLabel(editor.displayTitle)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("project.\(editor.displayTitle)")
    }
}

// MARK: - Detail

/// One project's page: a big title, where it lives, then its task list over its notes —
/// the same two parts as a brain dump, with a label on each.
struct ProjectDetail: View {
    @Environment(AppState.self) private var appState
    @Environment(PlannerStore.self) private var store
    @Bindable var editor: ProjectEditor
    @FocusState private var titleFocused: Bool

    var body: some View {
        let _ = store.revision
        let folders = store.folderRecords()
        let folderID = store.projectRecord(editor.id)?.folderID
        VStack(alignment: .leading, spacing: 0) {
            TextField("", text: $editor.title, prompt: Text("Untitled project").foregroundStyle(Theme.inkFaint))
                .textFieldStyle(.plain)
                .font(Theme.weekHeading)
                .foregroundStyle(Theme.ink)
                .focused($titleFocused)
                .accessibilityLabel("Project title")
                .accessibilityIdentifier("project.title")

            HStack(spacing: 6) {
                Menu {
                    Button("No folder") { store.moveProject(editor.id, to: nil) }
                        .disabled(folderID == nil)
                    if !folders.isEmpty { Divider() }
                    ForEach(folders) { folder in
                        Button(folder.name) { store.moveProject(editor.id, to: folder.id) }
                            .disabled(folderID == folder.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 10, weight: .semibold))
                        Text(folderID.flatMap { id in folders.first { $0.id == id }?.name } ?? "No folder")
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Move this project to another folder")
                .accessibilityLabel("Folder")
                .accessibilityIdentifier("project.folder")

                Text("·").font(Theme.caption).foregroundStyle(Theme.inkFaint)
                Text("Started \(editor.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkFaint)
            }
            .padding(.top, 2)

            Hairline()
                .padding(.top, 14)
                .padding(.bottom, 18)

            GeometryReader { geo in
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SectionLabel(text: "Tasks")
                            .fixedSize()
                        Spacer(minLength: 0)
                        TaskCount(tasks: editor.tasks)
                        TaskSuggestionsButton(
                            notes: editor.notes,
                            tasks: Binding(get: { editor.tasks }, set: { editor.tasks = $0 }),
                            idPrefix: "projectTask")
                    }
                    .padding(.bottom, 4)
                    CappedTaskList(tasks: $editor.tasks, idPrefix: "projectTask", day: appState.today,
                                   maxHeight: max(120, geo.size.height * 0.5), source: .project(editor.id))

                    FiledMailSection(projectID: editor.id, projectTitle: editor.displayTitle)
                        .padding(.top, 22)

                    SectionLabel(text: "Notes")
                        .padding(.top, 22)
                        .padding(.bottom, 2)
                    NotesEditor(
                        text: $editor.notes,
                        hint: "Everything about this project — thoughts, links, decisions. Tasks go in the list above.",
                        focusToken: 0,
                        accessibilityLabel: "Project notes")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(Theme.padding)
        .onChange(of: appState.pendingTitleFocusProjectID, initial: true) {
            guard appState.pendingTitleFocusProjectID == editor.id else { return }
            appState.pendingTitleFocusProjectID = nil
            titleFocused = true
        }
    }
}

struct ProjectsEmptyState: View {
    @Environment(PlannerStore.self) private var store
    @Environment(AppActions.self) private var actions

    var body: some View {
        let _ = store.revision
        VStack(spacing: 10) {
            Text(store.projectCount == 0 ? "No projects yet" : "Choose a project")
                .font(Theme.bodyMedium)
                .foregroundStyle(Theme.ink)
            Text("A project is a page for one thing you're working on: a title, a task list and room to think. Folders keep them in order.")
                .font(Theme.caption)
                .foregroundStyle(Theme.inkMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            Button("New Project") { actions.newProject(in: nil) }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .padding(.top, 4)
                .accessibilityIdentifier("projects.emptyNew")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Theme.padding)
    }
}
