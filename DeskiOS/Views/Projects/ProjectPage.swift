import SwiftUI

/// One project: back to the list, the folder it is in, a serif title, its tasks and its
/// notes. Everything typed writes straight through to the planner (saved on a short delay,
/// like a day's page) and reaches the Mac through *Sync my devices*.
struct ProjectPage: View {
    @Environment(AppModel.self) private var model
    @Bindable var editor: ProjectEditor

    @State private var newTask = ""
    @State private var confirmsDelete = false
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case title
        case newTask
        case task(UUID)
        case notes
    }

    var body: some View {
        let store = model.store
        let _ = store.revision
        let record = store.projectRecord(editor.id)
        let folders = store.folderRecords()
        let folder = record?.folderID.flatMap { id in folders.first { $0.id == id } }

        ScrollView {
            VStack(alignment: .leading, spacing: DeskTheme.sectionGap) {
                topBar(folders: folders, current: record?.folderID)
                titleBlock(folder: folder)
                tasks
                notes
            }
            .padding(.horizontal, DeskTheme.margin)
            .padding(.top, 6)
            .padding(.bottom, DeskTheme.tabBarClearance)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .onAppear {
            // A project made a moment ago starts with the cursor in its title.
            if editor.isUntitled && editor.notes.isEmpty && editor.tasks.isEmpty { focus = .title }
        }
        .onChange(of: focus) { old, _ in
            if case .task? = old { editor.tasks.pruneBlank() }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focus = nil }
            }
        }
        .confirmationDialog("Delete “\(editor.displayTitle)”?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Project", role: .destructive) {
                let id = editor.id
                model.closeProject()
                store.deleteProject(id)
            }
        } message: {
            Text("Its tasks and notes are deleted too, here and on your other devices.")
        }
    }

    // MARK: Top

    private func topBar(folders: [FolderRecord], current: UUID?) -> some View {
        HStack(spacing: 8) {
            Button { model.closeProject() } label: {
                HStack(spacing: 6) {
                    Image("icon/chevL")
                        .foregroundStyle(DeskTheme.textPrimary)
                        .frame(width: 36, height: 36)
                        .background(DeskTheme.bgSurface, in: Circle())
                        .overlay(Circle().strokeBorder(DeskTheme.borderSubtle, lineWidth: 1))
                    Text("Projects")
                        .font(DeskFont.link)
                        .foregroundStyle(DeskTheme.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Back to projects")

            Spacer(minLength: 8)

            Menu {
                Menu("Move to", systemImage: "folder") {
                    Button("No folder") { model.store.moveProject(editor.id, to: nil) }
                        .disabled(current == nil)
                    ForEach(folders) { folder in
                        Button(folder.name) { model.store.moveProject(editor.id, to: folder.id) }
                            .disabled(current == folder.id)
                    }
                }
                Button("Delete Project…", systemImage: "trash", role: .destructive) { confirmsDelete = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DeskTheme.textPrimary)
                    .frame(width: 36, height: 36)
                    .background(DeskTheme.bgSurface, in: Circle())
                    .overlay(Circle().strokeBorder(DeskTheme.borderSubtle, lineWidth: 1))
                    .contentShape(Circle())
            }
            .accessibilityLabel("Project actions")
        }
        .frame(height: 38)
    }

    private func titleBlock(folder: FolderRecord?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let folder {
                Label(folder.name, systemImage: "folder")
                    .font(DeskFont.sectionTrailing)
                    .foregroundStyle(DeskTheme.textSecondary)
                    .labelStyle(.titleAndIcon)
            }
            TextField("", text: titleBinding,
                      prompt: Text("Untitled project").foregroundStyle(DeskTheme.textTertiary),
                      axis: .vertical)
                .font(DeskFont.title)
                .foregroundStyle(DeskTheme.textPrimary)
                .focused($focus, equals: .title)
                .submitLabel(.next)
                .accessibilityLabel("Project title")
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.top, 10)
    }

    /// Return in the title moves on to the task list instead of adding a line break.
    private var titleBinding: Binding<String> {
        Binding { editor.title } set: { value in
            guard value.contains("\n") else {
                editor.title = value
                return
            }
            editor.title = value.replacingOccurrences(of: "\n", with: "")
            focus = .newTask
        }
    }

    // MARK: Tasks

    private var tasks: some View {
        let shown = editor.tasks.filter { !$0.isBlankText || focus == .task($0.id) }
        let trailing = shown.isEmpty ? nil : "\(shown.doneCount) of \(shown.count) done"
        return VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Tasks", trailing: trailing)

            HStack(spacing: 12) {
                Image("icon/addc")
                    .foregroundStyle(DeskTheme.textTertiary)
                TextField("", text: $newTask, prompt: Text("Add a task…").foregroundStyle(DeskTheme.textTertiary))
                    .font(DeskFont.task)
                    .foregroundStyle(DeskTheme.textPrimary)
                    .focused($focus, equals: .newTask)
                    .submitLabel(.done)
                    .onSubmit(addTask)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .onTapGesture { focus = .newTask }

            ForEach(editor.tasks) { task in
                taskRow(task)
            }
        }
    }

    private func addTask() {
        let text = newTask.trimmingCharacters(in: .whitespaces)
        newTask = ""
        guard !text.isEmpty else { return }
        editor.tasks.insert(TaskItem(text: text), at: 0)
        focus = .newTask   // keep the keyboard up for the next one
    }

    private func taskRow(_ task: TaskItem) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Button {
                    editor.tasks.toggle(id: task.id, on: model.today)
                } label: {
                    Checkbox(isOn: task.isDone)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(task.isDone ? "Done" : "Not done")

                TextField("", text: taskBinding(task.id), axis: .vertical)
                    .focused($focus, equals: .task(task.id))
                    .font(DeskFont.task)
                    .strikethrough(task.isDone)
                    .foregroundStyle(task.isDone ? DeskTheme.textTertiary : DeskTheme.textPrimary)
                    .padding(.vertical, 3.5)
            }
            Rule()
        }
        .contextMenu {
            Button("Delete Task", systemImage: "trash", role: .destructive) {
                editor.tasks.remove(id: task.id)
            }
        }
    }

    /// Return ends editing instead of adding a line break to a task.
    private func taskBinding(_ id: UUID) -> Binding<String> {
        Binding {
            editor.tasks.first { $0.id == id }?.text ?? ""
        } set: { value in
            editor.tasks.setText(value.replacingOccurrences(of: "\n", with: ""), id: id)
            if value.contains("\n") { focus = nil }
        }
    }

    // MARK: Notes

    private var notes: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Notes")
            TextField("", text: $editor.notes,
                      prompt: Text("Anything worth keeping about this…").foregroundStyle(DeskTheme.textTertiary),
                      axis: .vertical)
                .font(DeskFont.note)
                .lineSpacing(4)
                .lineLimit(6...)
                .foregroundStyle(DeskTheme.textSecondary)
                .focused($focus, equals: .notes)
                .accessibilityLabel("Notes")
        }
    }
}
