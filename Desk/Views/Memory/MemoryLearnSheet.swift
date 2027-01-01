import SwiftUI

/// Runs the reading: one item after the other through the chosen model, then a list to tick.
@MainActor
@Observable
final class MemoryLearning {
    enum Step {
        case choose
        case reading(title: String, done: Int, total: Int)
        case review
        case failed(String)
    }

    var step: Step = .choose
    var found: [MemorySuggestion] = []
    /// What was read to the end: key → its text, to skip next time if it hasn't changed.
    private(set) var read: [String: String] = [:]
    private(set) var failures: [String] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ pieces: [ChatPiece], known: [MemoryFact], provider: any ModelProvider) {
        found = []
        read = [:]
        failures = []
        let subjects = MemoryStore.subjects(of: known).map(\.name)
        task = Task { [weak self] in
            var all: [MemorySuggestion] = []
            for (i, piece) in pieces.enumerated() {
                self?.step = .reading(title: piece.title, done: i, total: pieces.count)
                do {
                    let used = subjects + Set(all.map(\.subject)).subtracting(subjects).sorted()
                    all += try await MemoryLearner.suggestions(from: piece, subjects: used, provider: provider)
                    self?.read[MemoryLearner.key(piece.source)] = piece.text
                } catch {
                    if Task.isCancelled { break }
                    self?.failures.append("\(piece.title): \(error.localizedDescription)")
                    // A wrong key or a server that's off fails the same way every time.
                    if i == 2, self?.read.isEmpty == true { break }
                }
            }
            guard let self else { return }
            self.found = MemoryLearner.sifted(all, known: known)
            if self.read.isEmpty {
                self.step = Task.isCancelled ? .choose : .failed(self.failures.first ?? "Nothing was read.")
            } else {
                self.step = .review
            }
        }
    }

    /// Stops reading; what was found so far is kept for review.
    func stop() { task?.cancel() }
}

/// “Learn from My Desk”: pick projects, meetings and files, let a model read them, keep what's right.
struct MemoryLearnSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AssistantModel.self) private var chat
    @Environment(MemoryModel.self) private var memory
    @Environment(PlannerStore.self) private var store
    @State private var learning = MemoryLearning()
    @State private var groups: [ChatContext.ChoiceGroup] = []
    @State private var chosen: Set<ChatSource> = []
    @State private var alreadyRead: Set<ChatSource> = []

    private var context: ChatContext { ChatContext(store: store, library: LibraryWorkspace(root: chat.libraryURL)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Learn from my Desk")
                .font(.system(size: 18, weight: .medium, design: .serif))
                .foregroundStyle(Theme.ink)
            switch learning.step {
            case .choose: choose
            case .reading(let title, let done, let total): reading(title, done, total)
            case .review: review
            case .failed(let message): failed(message)
            }
        }
        .padding(24)
        .frame(width: 600, height: 560, alignment: .topLeading)
        .background(Theme.surface)
        .onAppear(perform: load)
        .onDisappear { learning.stop() }
    }

    private func load() {
        chat.reloadProviders()
        let context = context
        // A meeting's own page in Projects holds the same transcript.
        let meetingPages = Set(store.meetingRecords().compactMap(\.projectID))
        groups = context.groups().filter { $0.id != "subjects" }.compactMap { group in
            // Projects one by one, so each memory points at its own page.
            let choices = group.choices.filter {
                switch $0.source {
                case .folder: false
                case .project(let id): !meetingPages.contains(id)
                default: true
                }
            }
            return choices.isEmpty ? nil : .init(id: group.id, title: group.title, symbol: group.symbol, choices: choices)
        }
        let keys = (try? memory.store.readKeys()) ?? []
        alreadyRead = Set(groups.flatMap(\.choices).map(\.source).filter { source in
            let key = MemoryLearner.key(source)
            guard keys.contains(key), let text = context.piece(source)?.text else { return false }
            return (try? memory.store.wasRead(key, text: text)) ?? false
        })
    }

    // MARK: Choose

    private var choose: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pick what to read. A model looks for lasting facts about you, and you choose which ones to keep.")
                .font(Theme.body).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            if groups.isEmpty {
                Text("There are no projects, meetings or files to read yet.").foregroundStyle(Theme.inkMuted)
            } else {
                HStack(spacing: 14) {
                    Button("Everything new") { chosen = Set(groups.flatMap(\.choices).map(\.source)).subtracting(alreadyRead) }
                    Button("None") { chosen = [] }.disabled(chosen.isEmpty)
                }
                .buttonStyle(.plain)
                .font(Theme.caption)
                .foregroundStyle(Theme.accent)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(groups) { group in
                        SectionLabel(text: group.title).padding(.top, 10)
                        ForEach(group.choices) { choice in
                            Toggle(isOn: Binding(get: { chosen.contains(choice.source) },
                                                 set: { if $0 { chosen.insert(choice.source) } else { chosen.remove(choice.source) } })) {
                                HStack {
                                    Text(choice.title).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if alreadyRead.contains(choice.source) {
                                        Text("Read already").font(Theme.caption).foregroundStyle(Theme.inkMuted)
                                    }
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            Text(destination).font(Theme.caption).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                Button(chosen.isEmpty ? "Read" : "Read \(chosen.count) item\(chosen.count == 1 ? "" : "s")", action: start)
                    .buttonStyle(FilledButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || !isReady)
            }
        }
    }

    private var isReady: Bool {
        guard let config = chat.selected, !config.model.isEmpty else { return false }
        return !config.kind.needsAPIKey || chat.hasKey(config)
    }

    private var destination: String {
        guard let config = chat.selected, isReady else {
            return "Set up a model in Chat first (the gear at the top): Claude, ChatGPT, or a local one like Ollama."
        }
        let where_ = config.isLocal ?? config.kind.isLocalByDefault
            ? "which runs on your own machine. Nothing goes to a cloud service."
            : "over the internet with your key, which costs API usage."
        return "The text of what you pick, and the names of your memory's subjects, go to \(config.name) (\(config.model)), \(where_) To use another model, choose it in Chat."
    }

    private func start() {
        guard let config = chat.selected else { return }
        let context = context
        let pieces = groups.flatMap(\.choices).map(\.source).filter { chosen.contains($0) }.compactMap { context.piece($0) }
        learning.start(pieces, known: memory.facts, provider: chat.makeProvider(config))
    }

    // MARK: Reading and review

    private func reading(_ title: String, _ done: Int, _ total: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reading “\(title)”").font(Theme.body).foregroundStyle(Theme.ink).lineLimit(1)
            ProgressView(value: Double(done), total: Double(max(total, 1)))
            Text("\(done) of \(total) done").font(Theme.caption).foregroundStyle(Theme.inkMuted)
            Spacer()
            HStack {
                Spacer()
                Button("Stop") { learning.stop() }.buttonStyle(QuietButtonStyle(prominent: true)).keyboardShortcut(.cancelAction)
            }
        }
    }

    private var review: some View {
        let picked = learning.found.filter(\.isPicked)
        return VStack(alignment: .leading, spacing: 12) {
            Text(learning.found.isEmpty ? "Nothing new was found in what you picked." : "Untick what's wrong or not worth keeping. You can correct the rest here or later.")
                .font(Theme.body).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            if let first = learning.failures.first {
                Label("\(learning.failures.count) item\(learning.failures.count == 1 ? "" : "s") couldn't be read. \(first)", systemImage: "exclamationmark.triangle")
                    .font(Theme.caption).foregroundStyle(Theme.danger).lineLimit(3)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach($learning.found) { $item in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Toggle("Keep", isOn: $item.isPicked).labelsHidden().toggleStyle(.checkbox)
                            VStack(alignment: .leading, spacing: 2) {
                                TextField("Memory", text: $item.text, axis: .vertical).textFieldStyle(.plain).font(Theme.body)
                                Text([item.subject, item.source.title].compactMap { $0 }.joined(separator: " · "))
                                    .font(Theme.caption).foregroundStyle(Theme.inkMuted).lineLimit(1)
                                if let close = item.closeTo {
                                    Text("Close to what you have: \(close)").font(Theme.caption).foregroundStyle(Theme.inkMuted).lineLimit(2)
                                }
                            }
                        }
                        .opacity(item.isPicked ? 1 : 0.6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            if let problem = memory.problem { Text(problem).font(Theme.caption).foregroundStyle(Theme.danger) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                Button(picked.isEmpty ? "Done" : "Keep \(picked.count)") {
                    if memory.keep(picked, read: learning.read) { dismiss() }
                }
                .buttonStyle(FilledButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(picked.contains { $0.text.trimmingCharacters(in: .whitespaces).isEmpty })
            }
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message).font(Theme.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer()
            HStack {
                Spacer()
                Button("Back") { learning.step = .choose }.buttonStyle(FilledButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
    }
}
