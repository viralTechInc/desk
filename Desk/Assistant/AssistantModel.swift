import Foundation
import Observation

/// One line of the conversation as the screen shows it.
struct AssistantLine: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case user, assistant, tool, error }
    let id = UUID()
    var kind: Kind
    var text: String
    var imageCount = 0
    /// Titles of the Desk items shared with this message.
    var shared: [String] = []
    /// The memories that went along with this message.
    var memories: [String] = []
}

/// A tool waiting for the person's yes.
struct PendingApproval: Identifiable {
    let id = UUID()
    let call: ToolCall
    let effect: ToolEffect
    let answer: CheckedContinuation<Bool, Never>

    var summary: String {
        let args = call.arguments.objectValue ?? [:]
        let detail = ["path", "from", "to", "project", "name", "title", "date", "start", "end",
                      "text", "column", "due", "plan_day", "plan_week", "subject", "fact"].compactMap { key in args[key]?.stringValue.map { "\(key): \($0)" } }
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
    /// What the model may reach beyond the messages. The Mac's Chat page lets the person
    /// choose; the Assistant window and the iPhone keep `canOrganize`.
    var access: ChatAccess {
        didSet {
            if let accessKey { defaults.set(access.rawValue, forKey: accessKey) }
            // The tools a session offers are fixed, so a change starts a new chat.
            if oldValue != access { newConversation() }
        }
    }
    /// The Desk items picked for this chat, in the order picked.
    var picked: [ChatSource] = [] {
        didSet { if let pickedKey, let data = try? JSONEncoder().encode(picked) { defaults.set(data, forKey: pickedKey) } }
    }
    /// What each item looked like when it was last sent, so only new or changed items go again.
    private(set) var sentFingerprints: [ChatSource: Int] = [:]
    /// What is being typed; the Chat page shows which memories fit it before it's sent.
    var draft = ""
    /// Whether memories that fit go along with each message and the model may look up others,
    /// chosen per access: off to begin
    /// with in “only what I pick”, on where the model may look around by itself anyway.
    private var memoryChoice: [ChatAccess: Bool] = [:]
    /// Memories taken out of this chat by hand.
    var leftOutMemories: Set<UUID> = []
    /// The words of each memory already sent in this chat, so it isn't sent twice.
    private var sentMemories: [UUID: String] = [:]
    private(set) var lines: [AssistantLine] = []
    private(set) var isWorking = false
    var pendingApproval: PendingApproval?

    /// The connected mailboxes, for the Chat page only (the Assistant window never sees mail).
    @ObservationIgnored var mail: (any MailReading)?

    @ObservationIgnored private let store: PlannerStore?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let accessKey: String?
    @ObservationIgnored private let pickedKey: String?
    @ObservationIgnored private let chatKey: String?
    @ObservationIgnored private var session: AgentSession?
    /// The session the conversation was in before its tools changed.
    @ObservationIgnored private var earlier: AgentSession?
    @ObservationIgnored private var task: Task<Void, Never>?

    enum Keys {
        static let providers = "assistant.providers"
        static let selected = "assistant.selectedProvider"
        static let approval = "assistant.approval"
    }

    /// `chatKey`: when given, the chat's access and picked items are remembered under keys that
    /// start with it, and access starts at "only what I pick".
    init(store: PlannerStore?, defaults: UserDefaults = .standard, chatKey: String? = nil) {
        self.store = store
        self.defaults = defaults
        self.chatKey = chatKey
        self.accessKey = chatKey.map { "\($0).access" }
        self.pickedKey = chatKey.map { "\($0).picked" }
        if let chatKey {
            self.access = ChatAccess(rawValue: defaults.string(forKey: "\(chatKey).access") ?? "") ?? .pickedOnly
            if let data = defaults.data(forKey: "\(chatKey).picked"), let saved = try? JSONDecoder().decode([ChatSource].self, from: data) {
                self.picked = saved
            }
            var choice: [ChatAccess: Bool] = [:]
            for access in ChatAccess.allCases {
                if let on = defaults.object(forKey: "\(chatKey).memory.\(access.rawValue)") as? Bool { choice[access] = on }
            }
            self.memoryChoice = choice
        } else {
            self.access = .canOrganize
        }
        var saved: [ProviderConfig] = []
        if let data = defaults.data(forKey: Keys.providers), let decoded = try? JSONDecoder().decode([ProviderConfig].self, from: data) {
            saved = decoded
        }
        // The starting models are saved at once: each key is filed under its model's id, so an
        // id made afresh on every launch would make a saved key look gone.
        let isFirstRun = saved.isEmpty
        if isFirstRun { saved = [ProviderConfig(kind: .anthropic), ProviderConfig(kind: .ollama)] }
        self.providers = saved
        self.approval = ApprovalPolicy(rawValue: defaults.string(forKey: Keys.approval) ?? "") ?? .askBeforeDestructive
        let selected = defaults.string(forKey: Keys.selected).flatMap(UUID.init(uuidString:))
        self.selectedID = saved.contains { $0.id == selected } ? selected : saved.first?.id
        if isFirstRun { persist() }
    }

    var selected: ProviderConfig? { providers.first { $0.id == selectedID } }

    /// Picks up models added or changed in another assistant screen (they share the same list).
    func reloadProviders() {
        guard let data = defaults.data(forKey: Keys.providers), let saved = try? JSONDecoder().decode([ProviderConfig].self, from: data),
              !saved.isEmpty, saved != providers else { return }
        providers = saved
        if !saved.contains(where: { $0.id == selectedID }) { selectedID = saved.first?.id } else { switchProvider() }
    }

    // MARK: Picked items

    func isPicked(_ source: ChatSource) -> Bool { picked.contains(source) }

    func togglePicked(_ source: ChatSource) {
        if let i = picked.firstIndex(of: source) { picked.remove(at: i) } else { picked.append(source) }
    }

    /// True when this item went to the model earlier in the chat, unchanged since.
    func wasSent(_ piece: ChatPiece) -> Bool { sentFingerprints[piece.source] == piece.text.hashValue }

    var libraryURL: URL { libraryOverride ?? DeskAssistant.defaultLibraryURL() }
    /// Tests give a folder of their own.
    @ObservationIgnored var libraryOverride: URL?

    // MARK: Memories

    var usesMemory: Bool {
        get { memoryChoice[access] ?? (access != .pickedOnly) }
        set {
            guard newValue != usesMemory else { return }
            memoryChoice[access] = newValue
            // A session's tools are fixed: the next message starts one with the same conversation.
            if let session { earlier = session }
            session = nil
            if let chatKey { defaults.set(newValue, forKey: "\(chatKey).memory.\(access.rawValue)") }
        }
    }

    /// The memories that would go along with `text`: the ones that fit, less those already
    /// sent, taken out, or in a subject that is picked as a whole.
    func memories(for text: String) async -> [MemoryFact] {
        guard usesMemory, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let memory = MemoryStore(root: libraryURL)
        let found = await Task.detached(priority: .userInitiated) {
            MemorySearch().recall(for: text, in: (try? memory.facts()) ?? [])
        }.value
        let pickedSubjects = Set(picked.compactMap { if case .memory(let name) = $0 { MemoryText.key(name) } else { nil } })
        return found.filter {
            !leftOutMemories.contains($0.id) && sentMemories[$0.id] != $0.text && !pickedSubjects.contains(MemoryText.key($0.subject))
        }
    }

    /// Everything that goes in front of a message, exactly as the model gets it.
    func front(memories: [MemoryFact], sharing pieces: [ChatPiece]) -> String {
        todayLine + MemoryStore.block(memories) + ChatContext.preamble(pieces)
    }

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

    func hasKey(_ config: ProviderConfig) -> Bool { key(for: config) != nil }

    func makeProvider(_ config: ProviderConfig) -> any ModelProvider {
        ProviderFactory.make(config, apiKey: key(for: config))
    }

    /// The model's own key, or for Claude the key saved in Settings → AI, so one Claude key
    /// serves the whole app wherever it was typed.
    func key(for config: ProviderConfig) -> String? {
        if let own = AssistantKeys.read(config.keychainAccount) { return own }
        guard config.kind == .anthropic else { return nil }
        return SecretStore(service: Self.settingsKeyService).read(Self.settingsKeyAccount)
    }

    /// Where Settings → AI keeps the Claude key (`Keychain.service`, `AppSettings.claudeKeyAccount`).
    nonisolated static let settingsKeyService = "ca.viraltech.desk"
    nonisolated static let settingsKeyAccount = "claude-api-key"

    /// The models the server has, or a sentence saying why it could not be reached.
    func check(_ config: ProviderConfig, apiKey: String?) async -> Result<[String], ModelError> {
        let typed = apiKey?.isEmpty == false ? apiKey : key(for: config)
        do {
            return .success(try await ModelCatalog.listModels(config, apiKey: typed))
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
        earlier = nil
        lines = []
        sentFingerprints = [:]
        sentMemories = [:]
        leftOutMemories = []
        isWorking = false
    }

    func stop() {
        task?.cancel()
    }

    /// Sends a message. `sharing`: the picked items, written out; those already sent unchanged
    /// in this chat are left out, the rest go in front of the message.
    func send(_ text: String, images: [ImageInput] = [], sharing: [ChatPiece] = []) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty, !isWorking, let config = selected else { return }
        let fresh = sharing.filter { !wasSent($0) }
        lines.append(AssistantLine(kind: .user, text: trimmed, imageCount: images.count, shared: fresh.map(\.title)))
        for piece in fresh { sentFingerprints[piece.source] = piece.text.hashValue }
        let line = lines[lines.count - 1].id
        isWorking = true
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let memories = await self.memories(for: trimmed)
                try Task.checkCancellation()
                let outgoing = self.front(memories: memories, sharing: fresh) + (trimmed.isEmpty ? "(see the attached image)" : trimmed)
                let session = try await self.currentSession(config)
                for fact in memories { self.sentMemories[fact.id] = fact.text }
                if let i = self.lines.firstIndex(where: { $0.id == line }) { self.lines[i].memories = memories.map(\.text) }
                let turn = try await session.send(outgoing, images: images) { event in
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

    /// The date line that goes in front of every message, so the model knows which day
    /// “tomorrow” is.
    var todayLine: String {
        CalendarTools.today(store?.now() ?? Date(), calendar: store?.calendar ?? DeskCalendar())
    }

    private func currentSession(_ config: ProviderConfig) async throws -> AgentSession {
        if let session { return session }
        let history = await earlier?.messages ?? []
        let made = try DeskAssistant.makeSession(
            provider: makeProvider(config), store: store, library: LibraryWorkspace(root: libraryURL),
            options: AgentOptions(effort: config.kind == .anthropic ? .high : nil, approval: approval), access: access,
            memory: usesMemory, mail: mail, meetings: accessKey != nil, history: history,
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
        earlier = nil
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
        if call.name == CalendarTools.addName {
            return ["title", "date", "start"].compactMap { args[$0]?.stringValue }.joined(separator: " · ")
        }
        if call.name == TaskTools.addName {
            return ["text", "project"].compactMap { args[$0]?.stringValue }.joined(separator: " · ")
        }
        // An id means nothing to a person; the changed words do.
        if call.name == TaskTools.updateName { return args["text"]?.stringValue ?? args["column"]?.stringValue }
        if let from = args["from"]?.stringValue, let to = args["to"]?.stringValue { return "\(from) → \(to)" }
        for key in ["fact", "path", "project", "title", "name", "query", "topic", "subject"] {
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
        case MemoryStore.rememberName: "Remembered"
        case MemoryStore.searchName: "Searched your memory"
        case MemoryStore.subjectsName: "Looked at your memory"
        case MemoryStore.updateName: "Corrected a memory"
        case MemoryStore.forgetName: "Forget a memory"
        case "projects_overview": "Looked at Projects"
        case "projects_read": "Read a project"
        case "projects_create_folder": "Made a project folder"
        case "projects_create": "Made a project"
        case "projects_add_notes": "Added to project notes"
        case "projects_add_tasks": "Added tasks"
        case "projects_move": "Moved a project"
        case CalendarTools.addName: "Add to your calendar"
        case CalendarTools.lookName: "Looked at your calendar"
        case TaskTools.addName: "Add a to-do"
        case TaskTools.listName: "Looked at your to-dos"
        case TaskTools.updateName: "Change a to-do"
        case MailTools.listName: "Looked at your unread mail"
        case MailTools.searchName: "Searched your mail"
        case MailTools.readName: "Read an email"
        case MeetingTools.listName: "Looked at your meetings"
        case MeetingTools.readName: "Read a meeting"
        default: tool
        }
    }
}
