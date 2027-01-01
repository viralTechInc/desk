import SwiftUI

/// Memory: everything Desk knows about its owner. Subjects on the left; on the right the
/// facts, each with where it came from, to correct, file elsewhere or forget. Chats look
/// things up here; nothing on this page is sent anywhere by being here.
struct MemoryView: View {
    @Environment(MemoryModel.self) private var memory
    @State private var query = ""
    @State private var found: [MemoryFact]?
    @State private var newText = ""
    @State private var newSubject = ""
    @State private var learning = false
    @State private var renaming: String?
    @State private var newName = ""
    @State private var forgetting: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(showsNavigation: false) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("Memory")
                        .font(Theme.weekHeading)
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    if !memory.facts.isEmpty {
                        Text("\(memory.facts.count) thing\(memory.facts.count == 1 ? "" : "s") Desk knows about you")
                            .font(Theme.caption).foregroundStyle(Theme.inkMuted)
                    }
                    Button { learning = true } label: { Label("Learn from My Desk…", systemImage: "text.magnifyingglass") }
                        .buttonStyle(QuietButtonStyle(prominent: true))
                        .accessibilityIdentifier("memory.learn")
                }
            }
            HStack(spacing: 0) {
                subjectList
                    .frame(width: Theme.sidebarWidth)
                Hairline(vertical: true)
                page
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, Theme.pageBottom)
        }
        .onAppear { memory.reload() }
        .task(id: SearchKey(query: query, facts: memory.facts)) { await search() }
        .sheet(isPresented: $learning) { MemoryLearnSheet() }
        .alert("Rename subject", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { name in
            TextField("Name", text: $newName)
            Button("Rename") { memory.rename(name, to: newName) }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Giving it another subject's name puts the two together.")
        }
        .alert("Forget everything here?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), presenting: forgetting) { name in
            Button("Forget", role: .destructive) { memory.forget(Set(memory.facts.filter { $0.subject == name }.map(\.id))) }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text("Every memory under “\(name)” is removed.")
        }
    }

    private struct SearchKey: Equatable {
        let query: String
        let facts: [MemoryFact]
    }

    private func search() async {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { found = nil; return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let facts = memory.facts
        let result = await Task.detached(priority: .userInitiated) { MemorySearch().rank(words, in: facts).map(\.fact) }.value
        // What is being typed may be half a word.
        let typed = facts.filter { $0.text.localizedStandardContains(words) || $0.subject.localizedStandardContains(words) }
        guard !Task.isCancelled else { return }
        found = typed + result.filter { fact in !typed.contains { $0.id == fact.id } }
    }

    // MARK: Subjects

    private var subjectList: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search your memory", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding([.horizontal, .top], 12)
                .accessibilityIdentifier("memory.search")
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    subjectRow(nil, "Everything", memory.facts.count)
                    ForEach(memory.subjects, id: \.name) { item in
                        subjectRow(item.name, item.name, item.count)
                            .contextMenu {
                                Button("Rename…") { newName = item.name; renaming = item.name }
                                Button("Forget All…", role: .destructive) { forgetting = item.name }
                            }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
    }

    private func subjectRow(_ subject: String?, _ name: String, _ count: Int) -> some View {
        let on = memory.subject == subject && found == nil
        return Button {
            query = ""
            found = nil
            memory.subject = subject
        } label: {
            HStack(spacing: 8) {
                Text(name)
                    .font(.system(size: 13.5, weight: on ? .semibold : .regular))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)").font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.inkMuted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Theme.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityIdentifier("memory.subject.\(name)")
    }

    // MARK: Facts

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            addRow
            Hairline()
            if let problem = memory.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.danger)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
            }
            if memory.facts.isEmpty {
                empty
            } else if let found, found.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sections, id: \.title) { section in
                            SectionLabel(text: section.title)
                                .padding(.horizontal, 20)
                                .padding(.top, 18)
                                .padding(.bottom, 4)
                            ForEach(section.facts) { fact in
                                MemoryRow(fact: fact, subjects: memory.subjects.map(\.name), showsSubject: found != nil)
                            }
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
            if !memory.forgotten.isEmpty { undoBar }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var sections: [(title: String, facts: [MemoryFact])] {
        if let found { return [("Found", found)] }
        let shown = memory.subject.map { open in memory.facts.filter { $0.subject == open } } ?? memory.facts
        let grouped = Dictionary(grouping: shown, by: \.subject)
        return MemoryStore.subjects(of: shown).map { item in
            (item.name, (grouped[item.name] ?? []).sorted { $0.lastChanged > $1.lastChanged })
        }
    }

    private var addRow: some View {
        HStack(spacing: 10) {
            TextField("Add something Desk should know about you", text: $newText,
                      prompt: Text("Add something Desk should know about you").foregroundStyle(Theme.inkMuted))
                .textFieldStyle(.plain)
                .font(Theme.body)
                .onSubmit(add)
                .accessibilityIdentifier("memory.new")
            if !newText.isEmpty {
                SubjectField(text: $newSubject, subjects: memory.subjects.map(\.name), prompt: memory.subject ?? "Subject")
                Button("Add", action: add)
                    .buttonStyle(FilledButtonStyle())
                    .accessibilityIdentifier("memory.add")
            }
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 48)
    }

    private func add() {
        guard !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let typed = newSubject.trimmingCharacters(in: .whitespaces)
        if memory.add(newText, subject: typed.isEmpty ? memory.subject ?? "" : typed) {
            newText = ""
            newSubject = ""
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Nothing remembered yet", systemImage: "brain")
        } description: {
            Text("Add something above, tell it to a model in Chat, or have a model read your projects and meetings and suggest what to keep. You choose what stays.")
        } actions: {
            Button("Learn from My Desk…") { learning = true }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var undoBar: some View {
        HStack(spacing: 12) {
            Text(memory.forgotten.count == 1 ? "Forgot “\(memory.forgotten[0].text)”" : "Forgot \(memory.forgotten.count) memories")
                .font(Theme.caption)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer()
            Button("Undo") { memory.undoForget() }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .accessibilityIdentifier("memory.undo")
            Button { memory.dismissUndo() } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle())
                .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Theme.canvas)
        .overlay(alignment: .top) { Hairline() }
    }
}

/// A subject to type, with the ones in use a click away.
private struct SubjectField: View {
    @Binding var text: String
    let subjects: [String]
    var prompt = "Subject"

    var body: some View {
        HStack(spacing: 2) {
            TextField("Subject", text: $text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .frame(width: 130)
                .accessibilityIdentifier("memory.subjectField")
            if !subjects.isEmpty {
                Menu {
                    ForEach(subjects, id: \.self) { name in Button(name) { text = name } }
                } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Choose a subject")
            }
        }
    }
}

/// One fact: its words, where it came from, and what can be done with it.
private struct MemoryRow: View {
    let fact: MemoryFact
    let subjects: [String]
    let showsSubject: Bool
    @Environment(MemoryModel.self) private var memory
    @Environment(PlannerStore.self) private var store
    @Environment(AppState.self) private var appState
    @State private var hovering = false
    @State private var editing = false
    @State private var text = ""
    @State private var subject = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing { editor } else { reader }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(hovering || editing ? Theme.surfaceRaised : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Edit", action: edit)
            Menu("Move to") {
                ForEach(subjects.filter { $0 != fact.subject }, id: \.self) { name in
                    Button(name) { memory.change(fact.id, text: fact.text, subject: name) }
                }
            }
            Divider()
            Button("Forget", role: .destructive) { memory.forget([fact.id]) }
        }
    }

    private var reader: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(fact.text)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                origin
                if let quote = fact.source.quote {
                    Text("“\(quote)”").font(Theme.caption.italic()).foregroundStyle(Theme.inkMuted).lineLimit(2)
                }
                if let before = fact.earlier?.last {
                    Text("Was: \(before.text)").font(Theme.caption).foregroundStyle(Theme.inkMuted).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                Button(action: edit) { Image(systemName: "pencil") }
                    .help("Correct it, or file it under another subject")
                    .accessibilityLabel("Edit")
                Button { memory.forget([fact.id]) } label: { Image(systemName: "trash") }
                    .help("Forget this")
                    .accessibilityLabel("Forget")
                    .accessibilityIdentifier("memory.forget")
            }
            .buttonStyle(IconButtonStyle())
            .opacity(hovering ? 1 : 0.35)
        }
    }

    private var origin: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10))
            if let open {
                Button(from, action: open)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    .help("Open it")
            } else {
                Text(from)
            }
            Text("· \(fact.lastChanged.formatted(date: .abbreviated, time: .omitted))" + (showsSubject ? " · \(fact.subject)" : ""))
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.inkMuted)
        .lineLimit(1)
    }

    private var from: String {
        let title = fact.source.title.flatMap { $0.isEmpty ? nil : $0 }
        return switch fact.source.kind {
        case .person: "You added this"
        case .chat: title.map { "From a chat (\($0))" } ?? "From a chat"
        case .project: title ?? "From a project"
        case .meeting: title ?? "From a meeting"
        case .file: title ?? "From a file"
        case .note: "From your “About me” note"
        case .recap: title ?? "From your screen recap"
        case .other: title ?? "Added by Desk"
        }
    }

    private var symbol: String {
        switch fact.source.kind {
        case .person: "person"
        case .chat: "bubble.left.and.bubble.right"
        case .project: "folder"
        case .meeting: "waveform"
        case .file, .note: "doc.text"
        case .recap: "display"
        case .other: "sparkle"
        }
    }

    /// Opens the project or meeting, when it still exists.
    private var open: (() -> Void)? {
        guard let id = fact.source.reference.flatMap(UUID.init(uuidString:)) else { return nil }
        switch fact.source.kind {
        case .project where store.projectRecord(id) != nil: return { appState.showProjects(selecting: id) }
        case .meeting where store.meetingRecords().contains { $0.id == id }: return { appState.showMeetings(selecting: id) }
        default: return nil
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Memory", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(Theme.body)
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit(save)
            HStack(spacing: 8) {
                SubjectField(text: $subject, subjects: subjects)
                Spacer()
                Button("Cancel") { editing = false }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(FilledButtonStyle())
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func edit() {
        text = fact.text
        subject = fact.subject
        editing = true
        focused = true
    }

    private func save() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if memory.change(fact.id, text: text, subject: subject) { editing = false }
    }
}
