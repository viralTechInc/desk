import Foundation
import Observation

/// One line of the conversation as the screen shows it.
struct AssistantLine: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case user, assistant, tool, error }
    let id = UUID()
    var kind: Kind
    var text: String
    var imageCount = 0
}

/// A tool waiting for the person's yes.
struct PendingApproval: Identifiable {
    let id = UUID()
    let call: ToolCall
    let effect: ToolEffect
    let answer: CheckedContinuation<Bool, Never>

    var summary: String {
        let args = call.arguments.objectValue ?? [:]
        let detail = ["path", "from", "to", "project", "name"].compactMap { key in args[key]?.stringValue.map { "\(key): \($0)" } }
        return ([AssistantModel.label(for: call.name)] + detail).joined(separator: "\n")
    }
}

/// The assistant screen's state, on Mac and iPhone: which models are set up, the
/// conversation, and the agent session behind it.
@MainActor
@Observable
final class AssistantModel {
    private(set) var providers: [ProviderConfig]
    var selectedID: UUID? {
        didSet {
            defaults.set(selectedID?.uuidString, forKey: Keys.selected)
            if oldValue != selectedID { switchProvider() }
        }
    }
    var approval: ApprovalPolicy {
        didSet {
            defaults.set(approval.rawValue, forKey: Keys.approval)
            if oldValue != approval { newConversation() }
        }
    }
    private(set) var lines: [AssistantLine] = []
    private(set) var isWorking = false
    var pendingApproval: PendingApproval?

    @ObservationIgnored private let store: PlannerStore?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var session: AgentSession?
    @ObservationIgnored private var task: Task<Void, Never>?

    enum Keys {
        static let providers = "assistant.providers"
        static let selected = "assistant.selectedProvider"
        static let approval = "assistant.approval"
    }

    init(store: PlannerStore?, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        var saved: [ProviderConfig] = []
        if let data = defaults.data(forKey: Keys.providers), let decoded = try? JSONDecoder().decode([ProviderConfig].self, from: data) {
            saved = decoded
        }
        if saved.isEmpty { saved = [ProviderConfig(kind: .anthropic), ProviderConfig(kind: .ollama)] }
        self.providers = saved
        self.approval = ApprovalPolicy(rawValue: defaults.string(forKey: Keys.approval) ?? "") ?? .askBeforeDestructive
        let selected = defaults.string(forKey: Keys.selected).flatMap(UUID.init(uuidString:))
        self.selectedID = saved.contains { $0.id == selected } ? selected : saved.first?.id
    }

    var selected: ProviderConfig? { providers.first { $0.id == selectedID } }

    var libraryURL: URL { DeskAssistant.defaultLibraryURL() }

    // MARK: Providers

    func save(_ config: ProviderConfig, apiKey: String?) {
        if let i = providers.firstIndex(where: { $0.id == config.id }) { providers[i] = config } else { providers.append(config) }
        if let apiKey { AssistantKeys.write(apiKey, account: config.keychainAccount) }
        persist()
        if config.id == selectedID { switchProvider() }
    }

    func remove(_ id: UUID) {
        guard let config = providers.first(where: { $0.id == id }) else { return }
        AssistantKeys.write("", account: config.keychainAccount)
        providers.removeAll { $0.id == id }
        persist()
        if selectedID == id { selectedID = providers.first?.id }
    }

    func hasKey(_ config: ProviderConfig) -> Bool { AssistantKeys.read(config.keychainAccount) != nil }

    func makeProvider(_ config: ProviderConfig) -> any ModelProvider {
        ProviderFactory.make(config, apiKey: AssistantKeys.read(config.keychainAccount))
    }

    /// The models the server has, or a sentence saying why it could not be reached.
    func check(_ config: ProviderConfig, apiKey: String?) async -> Result<[String], ModelError> {
        let key = apiKey?.isEmpty == false ? apiKey : AssistantKeys.read(config.keychainAccount)
        do {
            return .success(try await ModelCatalog.listModels(config, apiKey: key))
        } catch let error as ModelError {
            return .failure(error)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(providers) { defaults.set(data, forKey: Keys.providers) }
    }

    // MARK: Conversation

    /// Keeps the conversation and carries it on with the newly chosen model.
    private func switchProvider() {
        guard let config = selected else { return }
        if let session {
            let provider = makeProvider(config)
            Task { await session.use(provider) }
        }
    }

    func newConversation() {
        task?.cancel()
        answerApproval(false)
        session = nil
        lines = []
        isWorking = false
    }

    func stop() {
        task?.cancel()
    }

    func send(_ text: String, images: [ImageInput] = []) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty, !isWorking, let config = selected else { return }
        lines.append(AssistantLine(kind: .user, text: trimmed, imageCount: images.count))
        isWorking = true
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let session = try self.currentSession(config)
                let turn = try await session.send(trimmed.isEmpty ? "(see the attached image)" : trimmed, images: images) { event in
                    Task { @MainActor [weak self] in self?.show(event) }
                }
                if turn.stopReason == .refusal {
                    self.lines.append(AssistantLine(kind: .error, text: "The model declined this request."))
                }
            } catch is CancellationError {
                self.lines.append(AssistantLine(kind: .error, text: "Stopped."))
            } catch {
                self.lines.append(AssistantLine(kind: .error, text: error.localizedDescription))
            }
            self.isWorking = false
        }
    }

    private func currentSession(_ config: ProviderConfig) throws -> AgentSession {
        if let session { return session }
        let made = try DeskAssistant.makeSession(
            provider: makeProvider(config), store: store,
            options: AgentOptions(effort: config.kind == .anthropic ? .high : nil, approval: approval),
            // Holds the model strongly; newConversation() drops the session and with it this.
            approver: { [self] call, effect in
                await withCheckedContinuation { continuation in
                    Task { @MainActor in
                        self.pendingApproval?.answer.resume(returning: false)
                        self.pendingApproval = PendingApproval(call: call, effect: effect, answer: continuation)
                    }
                }
            })
        session = made
        return made
    }

    func answerApproval(_ allowed: Bool) {
        guard let pending = pendingApproval else { return }
        pendingApproval = nil
        pending.answer.resume(returning: allowed)
    }

    private func show(_ event: AgentEvent) {
        switch event {
        case .text(let text):
            lines.append(AssistantLine(kind: .assistant, text: text))
        case .toolFinished(let call, let result):
            let mark = result.isError ? "✗" : "✓"
            var line = "\(mark) \(Self.label(for: call.name))"
            if let target = Self.target(of: call) { line += ": \(target)" }
            if result.isError { line += " (\(result.text.prefix(120)))" }
            lines.append(AssistantLine(kind: .tool, text: line))
        case .toolDenied(let call):
            lines.append(AssistantLine(kind: .tool, text: "✗ Not allowed: \(Self.label(for: call.name))"))
        case .toolStarted, .usage:
            break
        }
    }

    nonisolated static func target(of call: ToolCall) -> String? {
        let args = call.arguments.objectValue ?? [:]
        if let from = args["from"]?.stringValue, let to = args["to"]?.stringValue { return "\(from) → \(to)" }
        for key in ["path", "project", "title", "name", "query", "topic"] {
            if let v = args[key]?.stringValue, !v.isEmpty { return v }
        }
        return nil
    }

    nonisolated static func label(for tool: String) -> String {
        switch tool {
        case "library_list": "Looked in a folder"
        case "library_read": "Read a file"
        case "library_search": "Searched the library"
        case "library_view_image": "Looked at an image"
        case "library_create_folder": "Made a folder"
        case "library_write_note": "Wrote a note"
        case "library_move": "Moved"
        case "library_delete": "Move to trash"
        case "memory_remember": "Remembered"
        case "projects_overview": "Looked at Projects"
        case "projects_read": "Read a project"
        case "projects_create_folder": "Made a project folder"
        case "projects_create": "Made a project"
        case "projects_add_notes": "Added to project notes"
        case "projects_add_tasks": "Added tasks"
        case "projects_move": "Moved a project"
        default: tool
        }
    }
}
