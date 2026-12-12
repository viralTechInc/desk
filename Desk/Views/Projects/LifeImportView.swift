import AppKit
import SwiftUI

/// Drives the life-data import sheet: choose files, run the import, look at the plan, add it.
@MainActor
@Observable
final class LifeImportController {
    enum Step {
        case choose
        case running(ImportProgress)
        case review(ImportPlan)
        case failed(String)
        case added(folders: Int, projects: Int)
    }

    var step: Step = .choose
    var urls: [URL] = []
    var useModel = true
    @ObservationIgnored private var task: Task<Void, Never>?

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.title = "Import Life Data"
        panel.message = "Choose your Claude or ChatGPT export (the .zip they email you), folders of notes, or pictures."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK else { return }
        var seen = Set(urls)
        for url in panel.urls where seen.insert(url).inserted { urls.append(url) }
    }

    func start(model: (any ImportLanguageModel)?) {
        let urls = self.urls
        let importer = LifeImporter(model: useModel ? model : nil, picturesFolder: ImportLedger.picturesFolder())
        step = .running(ImportProgress(phase: .reading))
        // Built here, where `self` is a plain reference, so the importer's progress
        // callback (which runs off the main actor) holds its own weak capture.
        let report: @Sendable (ImportProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, case .running = self.step else { return }
                self.step = .running(progress)
            }
        }
        task = Task { [weak self] in
            do {
                let containers: [any ImportContainer] = [try ImportContainers.open(urls)]
                let ledger = ImportLedger.load()
                let plan = try await importer.run(containers, ledger: ledger, progress: report)
                self?.step = .review(plan)
            } catch is CancellationError {
                self?.step = .choose
            } catch {
                self?.step = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        step = .choose
    }

    func add(_ plan: ImportPlan, to store: PlannerStore) {
        let counts = store.applyLifeImport(plan.folders)
        ImportLedger.record(plan.ledgerEntries)
        step = .added(folders: counts.folders, projects: counts.projects)
    }
}

struct LifeImportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PlannerStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(AssistantModel.self) private var chat
    @State private var controller = LifeImportController()
    /// Which model condenses: "settings" (the Claude key in Settings → AI) or a Chat model's id.
    @AppStorage("import.model") private var choice = "settings"

    private struct Option: Identifiable {
        let id: String
        let label: String
    }

    /// The models the import can use: the Claude key from Settings → AI, and every model set
    /// up for Chat that has a key or runs without one.
    private var options: [Option] {
        var list: [Option] = []
        if settings.claudeKeyPresent { list.append(Option(id: "settings", label: "Claude (key in Settings → AI)")) }
        for config in chat.providers where !config.model.isEmpty && (chat.hasKey(config) || !config.kind.needsAPIKey) {
            list.append(Option(id: config.id.uuidString, label: "\(config.name) · \(config.model)"))
        }
        return list
    }

    /// The model the import uses right now, or nil to condense on this Mac.
    private var model: (any ImportLanguageModel)? {
        let options = options
        let id = options.contains { $0.id == choice } ? choice : options.first?.id
        if id == "settings" {
            guard let key = Keychain.read(AppSettings.claudeKeyAccount) else { return nil }
            let name = settings.claudeModel.trimmingCharacters(in: .whitespaces)
            return ClaudeImportModel(client: ClaudeClient(apiKey: key, model: name.isEmpty ? ClaudeClient.defaultModel : name))
        }
        guard let id, let config = chat.providers.first(where: { $0.id.uuidString == id }) else { return nil }
        return HarnessImportModel(provider: chat.makeProvider(config))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Import life data")
                .font(.system(size: 18, weight: .medium, design: .serif))
                .foregroundStyle(Theme.ink)
            content
        }
        .padding(24)
        .frame(width: 560)
        .frame(minHeight: 320, alignment: .topLeading)
        .background(Theme.surface)
    }

    @ViewBuilder private var content: some View {
        switch controller.step {
        case .choose: chooseStep
        case .running(let progress): runningStep(progress)
        case .review(let plan): reviewStep(plan)
        case .failed(let message): failedStep(message)
        case .added(let folders, let projects): addedStep(folders: folders, projects: projects)
        }
    }

    private var chooseStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bring in your chats with Claude and ChatGPT, what they remember about you, your notes and your pictures. Desk removes duplicates, condenses each one, writes an “About me” page and sorts everything into folders in Projects. You see the result before anything is added.")
                .font(Theme.body).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Where to get your exports").font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.ink)
                Text("Claude: Settings → Privacy → Export data.  ChatGPT: Settings → Data controls → Export data. Both email you a .zip; choose it as it is.")
                    .font(Theme.caption).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(controller.urls, id: \.self) { url in
                    HStack {
                        Image(systemName: url.hasDirectoryPath ? "folder" : "doc.zipper").foregroundStyle(Theme.inkMuted)
                        Text(url.lastPathComponent).font(Theme.body).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer()
                        Button { controller.urls.removeAll { $0 == url } } label: { Image(systemName: "xmark") }
                            .buttonStyle(IconButtonStyle()).accessibilityLabel("Remove \(url.lastPathComponent)")
                    }
                }
                Button(controller.urls.isEmpty ? "Choose Files…" : "Add More…") { controller.choose() }
                    .buttonStyle(QuietButtonStyle(prominent: true))
            }
            if let model {
                Toggle(isOn: $controller.useModel) {
                    Text("Condense and sort with \(model.name)").font(Theme.body).foregroundStyle(Theme.ink)
                }
                if options.count > 1 {
                    Picker("Model", selection: Binding(get: { options.contains { $0.id == choice } ? choice : options[0].id },
                                                       set: { choice = $0 })) {
                        ForEach(options) { Text($0.label).tag($0.id) }
                    }
                    .disabled(!controller.useModel)
                }
                Text(controller.useModel
                     ? (model.isLocal
                        ? "Your conversations, notes and pictures go to \(model.name), which runs on your own machine. Nothing is sent to a cloud service; a big export can take a while."
                        : "Your conversations, notes and pictures are sent to \(model.name) with your API key to be summarized. This costs API usage; a big export can take a while.")
                     : "Without a model, Desk picks out the key sentences on this Mac and sorts by where things came from and their most common words.")
                    .font(Theme.caption).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Everything is condensed on this Mac. For real summaries and smarter folders, add a Claude key in Settings → AI, or set up a model in Chat (Claude, ChatGPT, or a local one like Ollama).")
                    .font(Theme.caption).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Import") { controller.start(model: model) }
                    .buttonStyle(FilledButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.urls.isEmpty)
            }
        }
    }

    private func runningStep(_ progress: ImportProgress) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(progress.phase.title + (progress.total > 0 ? " · \(progress.done) of \(progress.total)" : "…"))
                .font(Theme.body).foregroundStyle(Theme.ink)
            if progress.total > 0 {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Stop") { controller.cancel() }.buttonStyle(QuietButtonStyle(prominent: true)).keyboardShortcut(.cancelAction)
            }
        }
    }

    private func reviewStep(_ plan: ImportPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Self.summary(plan)).font(Theme.body).foregroundStyle(Theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            if let error = plan.stats.firstModelError {
                Text("\(plan.stats.modelFailures) item\(plan.stats.modelFailures == 1 ? " was" : "s were") condensed on this Mac because \(plan.modelName ?? "the model") failed: \(error)")
                    .font(Theme.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(plan.folders) { folder in
                        VStack(alignment: .leading, spacing: 3) {
                            Label(folder.name, systemImage: "folder").font(Theme.bodyMedium).foregroundStyle(Theme.ink)
                            ForEach(folder.projects) { project in
                                Text("\(project.title)  ·  \(project.itemIDs.count)")
                                    .font(Theme.caption).foregroundStyle(Theme.inkMuted).padding(.leading, 26)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
            HStack {
                Button("Start Over") { controller.step = .choose }.buttonStyle(QuietButtonStyle())
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Add to Projects") { controller.add(plan, to: store) }
                    .buttonStyle(FilledButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(plan.folders.isEmpty)
            }
        }
    }

    private func failedStep(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(message).font(Theme.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Back") { controller.step = .choose }.buttonStyle(QuietButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func addedStep(folders: Int, projects: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Added \(projects) project\(projects == 1 ? "" : "s") in \(folders) new folder\(folders == 1 ? "" : "s"). Pages that already existed got the new notes at the bottom. Undo (⌘Z) takes it all back.")
                .font(Theme.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(FilledButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
    }

    static func summary(_ plan: ImportPlan) -> String {
        let s = plan.stats
        var parts: [String] = []
        if s.conversations > 0 { parts.append("\(s.conversations) conversation\(s.conversations == 1 ? "" : "s")") }
        if s.notes > 0 { parts.append("\(s.notes) note\(s.notes == 1 ? "" : "s")") }
        if s.pictures > 0 { parts.append("\(s.pictures) picture\(s.pictures == 1 ? "" : "s")") }
        if s.memories > 0 { parts.append("\(s.memories) memor\(s.memories == 1 ? "y" : "ies")") }
        var text = parts.isEmpty ? "Nothing new to add." : "Condensed " + parts.joined(separator: ", ") + "."
        var skipped: [String] = []
        if s.duplicatesRemoved > 0 { skipped.append("\(s.duplicatesRemoved) duplicate\(s.duplicatesRemoved == 1 ? "" : "s")") }
        if s.alreadyImported > 0 { skipped.append("\(s.alreadyImported) already imported") }
        if s.emptySkipped > 0 { skipped.append("\(s.emptySkipped) empty") }
        if !skipped.isEmpty { text += " Left out " + skipped.joined(separator: ", ") + "." }
        text += " \(plan.projectCount) page\(plan.projectCount == 1 ? "" : "s") in \(plan.folders.count) folder\(plan.folders.count == 1 ? "" : "s")"
        text += s.sortedByModel ? ", sorted by \(plan.modelName ?? "the model")." : ", sorted on this Mac."
        return text
    }
}
