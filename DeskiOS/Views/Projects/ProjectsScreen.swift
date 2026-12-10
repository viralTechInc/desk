import SwiftUI

/// Projects: the same pages as the Mac's Projects view (a title, a task list and notes, kept
/// in folders), synced with the Mac through *Sync my devices*. The list shows top-level
/// projects first, then each folder with its projects; tapping one opens its page.
/// Projects are always the owner's: a partner's shared file never carries them.
struct ProjectsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        Group {
            if let id = model.openProjectID, let editor = store.projectEditor(for: id) {
                ProjectPage(editor: editor)
                    .id(id)
                    .transition(.move(edge: .trailing))
            } else {
                ProjectList()
                    .transition(.move(edge: .leading))
            }
        }
        .animation(.snappy(duration: 0.25), value: model.openProjectID)
        // A project deleted on the Mac while it was open here: go back to the list.
        .onChange(of: store.revision) {
            if let id = model.openProjectID, store.projectRecord(id) == nil { model.openProjectID = nil }
        }
    }
}

// MARK: - The list

private struct ProjectList: View {
    @Environment(AppModel.self) private var model
    @AppStorage("projects.collapsedFolders") private var collapsedRaw = ""

    /// The folder being named: a new one (`id == nil`) or a rename.
    @State private var naming: FolderNaming?
    @State private var folderToDelete: FolderRecord?
    @State private var projectToDelete: ProjectEditor?

    var body: some View {
        let store = model.store
        let _ = store.revision
        let folders = store.folderRecords()
        let loose = store.projectEditors(in: nil)

        ScrollView {
            VStack(alignment: .leading, spacing: DeskTheme.sectionGap) {
                header(count: store.projectCount)

                if loose.isEmpty && folders.isEmpty {
                    emptyState
                } else {
                    if !loose.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(loose) { editor in
                                row(editor, folders: folders)
                            }
                        }
                    }
                    ForEach(folders) { folder in
                        folderSection(folder, folders: folders)
                    }
                }
            }
            .padding(.horizontal, DeskTheme.margin)
            .padding(.top, 6)
            .padding(.bottom, DeskTheme.tabBarClearance)
        }
        .scrollIndicators(.hidden)
        .id(store.pageGeneration)
        .alert(naming?.id == nil ? "New Folder" : "Rename Folder", isPresented: namingShown) {
            TextField("Name", text: namingText)
            Button("Cancel", role: .cancel) { naming = nil }
            Button(naming?.id == nil ? "Create" : "Rename") { commitNaming() }
        }
        .confirmationDialog(folderToDelete.map { "Delete “\($0.name)”?" } ?? "",
                            isPresented: deleteFolderShown, titleVisibility: .visible) {
            Button("Delete Folder", role: .destructive) {
                if let folder = folderToDelete { store.deleteFolder(folder.id) }
                folderToDelete = nil
            }
        } message: {
            Text("The projects inside it are kept and move to the top of the list.")
        }
        .confirmationDialog(projectToDelete.map { "Delete “\($0.displayTitle)”?" } ?? "",
                            isPresented: deleteProjectShown, titleVisibility: .visible) {
            Button("Delete Project", role: .destructive) {
                if let project = projectToDelete { store.deleteProject(project.id) }
                projectToDelete = nil
            }
        } message: {
            Text("Its tasks and notes are deleted too, here and on your other devices.")
        }
    }

    // MARK: Header

    private func header(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("desk.")
                    .font(DeskFont.wordmark)
                    .foregroundStyle(DeskTheme.textPrimary)
                    .accessibilityLabel("Desk")
                Spacer(minLength: 8)
                Menu {
                    Button("New Project", systemImage: "doc.badge.plus") { model.newProject() }
                    Button("New Folder", systemImage: "folder.badge.plus") { naming = FolderNaming(id: nil, text: "") }
                } label: {
                    Image("icon/plus")
                        .foregroundStyle(DeskTheme.textPrimary)
                        .frame(width: 36, height: 36)
                        .background(DeskTheme.bgSurface, in: Circle())
                        .overlay(Circle().strokeBorder(DeskTheme.borderSubtle, lineWidth: 1))
                        .contentShape(Circle())
                }
                .accessibilityLabel("New project or folder")
            }
            .frame(height: 38)

            Text("Projects")
                .font(DeskFont.title)
                .foregroundStyle(DeskTheme.textPrimary)
                .frame(height: 42)
                .padding(.top, 10)
                .accessibilityAddTraits(.isHeader)

            SubtitleText(text: count == 0 ? "A page for each thing you’re working on"
                                          : DeskFormat.count(count, "project", "projects"))
                .frame(minHeight: 22)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No projects yet")
                .font(DeskFont.previewTitle)
                .foregroundStyle(DeskTheme.textPrimary)
            Text("A project is a page with a title, a task list and notes, and no date. Keep them in folders. With Sync my devices on, they’re the same projects as on your Mac.")
                .font(DeskFont.note)
                .foregroundStyle(DeskTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button { model.newProject() } label: {
                    Label("New Project", systemImage: "plus")
                        .font(DeskFont.link)
                        .foregroundStyle(DeskTheme.onAccent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(DeskTheme.accentBlue, in: Capsule())
                }
                .buttonStyle(PressableStyle())
                Button { naming = FolderNaming(id: nil, text: "") } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                        .font(DeskFont.link)
                        .foregroundStyle(DeskTheme.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(DeskTheme.controlTrack, in: Capsule())
                }
                .buttonStyle(PressableStyle())
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard()
    }

    // MARK: Folders

    private func folderSection(_ folder: FolderRecord, folders: [FolderRecord]) -> some View {
        let inside = model.store.projectEditors(in: folder.id)
        let isCollapsed = collapsed.contains(folder.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { setCollapsed(folder.id, !isCollapsed) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                            .foregroundStyle(DeskTheme.textTertiary)
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DeskTheme.textSecondary)
                        Text(folder.name.uppercased())
                            .font(DeskFont.sectionLabel)
                            .tracking(1.2)
                            .foregroundStyle(DeskTheme.textSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(inside.count)")
                            .font(DeskFont.sectionTrailing)
                            .foregroundStyle(DeskTheme.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(folder.name), \(DeskFormat.count(inside.count, "project", "projects"))")
                .accessibilityHint(isCollapsed ? "Shows its projects" : "Hides its projects")

                Button { model.newProject(in: folder.id) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DeskTheme.textSecondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("New project in \(folder.name)")
            }
            .padding(.vertical, 6)
            .contextMenu {
                Button("New Project", systemImage: "doc.badge.plus") { model.newProject(in: folder.id) }
                Button("Rename…", systemImage: "pencil") { naming = FolderNaming(id: folder.id, text: folder.name) }
                Button("Delete Folder…", systemImage: "trash", role: .destructive) { folderToDelete = folder }
            }

            if !isCollapsed {
                if inside.isEmpty {
                    Text("Empty. Tap + to add a project here.")
                        .font(DeskFont.subtitle)
                        .foregroundStyle(DeskTheme.textTertiary)
                        .padding(.vertical, 10)
                        .padding(.leading, 21)
                } else {
                    ForEach(inside) { editor in
                        row(editor, folders: folders)
                    }
                }
            }
        }
    }

    // MARK: Rows

    private func row(_ editor: ProjectEditor, folders: [FolderRecord]) -> some View {
        Button { model.openProject(editor.id) } label: {
            ProjectRow(editor: editor)
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Menu("Move to", systemImage: "folder") {
                let current = model.store.projectRecord(editor.id)?.folderID
                Button("No folder") { model.store.moveProject(editor.id, to: nil) }
                    .disabled(current == nil)
                ForEach(folders) { folder in
                    Button(folder.name) { model.store.moveProject(editor.id, to: folder.id) }
                        .disabled(current == folder.id)
                }
            }
            Button("Delete Project…", systemImage: "trash", role: .destructive) { projectToDelete = editor }
        }
    }

    // MARK: State

    private var collapsed: Set<UUID> {
        Set(collapsedRaw.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
    }

    private func setCollapsed(_ id: UUID, _ value: Bool) {
        var set = collapsed
        if value { set.insert(id) } else { set.remove(id) }
        collapsedRaw = set.map(\.uuidString).sorted().joined(separator: ",")
    }

    private var namingShown: Binding<Bool> {
        Binding { naming != nil } set: { if !$0 { naming = nil } }
    }

    private var namingText: Binding<String> {
        Binding { naming?.text ?? "" } set: { naming?.text = $0 }
    }

    private var deleteFolderShown: Binding<Bool> {
        Binding { folderToDelete != nil } set: { if !$0 { folderToDelete = nil } }
    }

    private var deleteProjectShown: Binding<Bool> {
        Binding { projectToDelete != nil } set: { if !$0 { projectToDelete = nil } }
    }

    private func commitNaming() {
        guard let naming else { return }
        self.naming = nil
        if let id = naming.id {
            model.store.renameFolder(id, to: naming.text)
        } else {
            model.store.createFolder(named: naming.text)
        }
    }
}

private struct FolderNaming {
    var id: UUID?
    var text: String
}

/// One project in the list: its title, then how many tasks are open and the first line of
/// its notes. Observes the editor, so a title typed on the Mac shows up here as it syncs.
private struct ProjectRow: View {
    let editor: ProjectEditor

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(editor.displayTitle)
                        .font(DeskFont.serifBody.weight(.medium))
                        .foregroundStyle(editor.isUntitled ? DeskTheme.textTertiary : DeskTheme.textPrimary)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(DeskFont.blockTime)
                            .foregroundStyle(DeskTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image("icon/chevR")
                    .foregroundStyle(DeskTheme.textTertiary)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            Rule()
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String? {
        var parts: [String] = []
        let open = editor.openTaskCount
        if open > 0 { parts.append(DeskFormat.count(open, "open task", "open tasks")) }
        let firstLine = editor.notes.split(whereSeparator: \.isNewline).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if !firstLine.isEmpty { parts.append(firstLine) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
