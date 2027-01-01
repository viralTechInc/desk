import SwiftUI

/// The assistant: a conversation with the chosen model, which can use Desk's tools. The
/// same screen runs in the Mac's Assistant window and on the iPhone.
struct AssistantView: View {
    @Bindable var model: AssistantModel
    /// The Desk items to share with the next message (the Mac's Chat page); nil elsewhere.
    var sharing: (@MainActor () -> [ChatPiece])? = nil
    /// Shown just above the message field (the Chat page's "what gets sent" bar).
    var composerAccessory: AnyView? = nil
    @State private var showsSettings = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            conversation
            Divider()
            if let composerAccessory { composerAccessory }
            composer
        }
        .onAppear { model.reloadProviders() }
        .sheet(isPresented: $showsSettings) {
            AssistantSettingsView(model: model)
        }
        .alert(item: $model.pendingApproval) { pending in
            Alert(title: Text("Allow this?"),
                  message: Text(pending.summary),
                  primaryButton: .destructive(Text("Allow")) { model.answerApproval(true) },
                  secondaryButton: .cancel(Text("Don't allow")) { model.answerApproval(false) })
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Picker("Model", selection: $model.selectedID) {
                ForEach(model.providers) { config in
                    Text("\(config.name) · \(config.model.isEmpty ? "no model" : config.model)").tag(Optional(config.id))
                }
            }
            .labelsHidden()
            .fixedSize()
            if let config = model.selected {
                Label(config.isLocal ?? config.kind.isLocalByDefault ? "Stays on your devices" : "Sent to \(config.name)",
                      systemImage: config.isLocal ?? config.kind.isLocalByDefault ? "lock" : "cloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("New", systemImage: "square.and.pencil") { model.newConversation() }
                .disabled(model.lines.isEmpty && !model.isWorking)
            Button("Settings", systemImage: "gearshape") { showsSettings = true }
                .help("Models and keys")
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if model.lines.isEmpty { empty }
                    ForEach(model.lines) { line in
                        LineView(line: line).id(line.id)
                    }
                    if model.isWorking {
                        ProgressView().controlSize(.small).padding(.leading, 4).id("working")
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.lines.count) {
                withAnimation { proxy.scrollTo(model.isWorking ? AnyHashable("working") : AnyHashable(model.lines.last?.id), anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private var empty: some View {
        if model.access == .pickedOnly {
            VStack(alignment: .leading, spacing: 8) {
                Text("Chat with your model about anything, or send it something to put on your calendar or your to-dos. To give it something from your Desk, pick it on the left.")
                    .foregroundStyle(.secondary)
                Text(model.usesMemory
                     ? "Your messages, the items you pick and what the model looks up in your memory are sent. Nothing else leaves Desk."
                     : "Only your messages and the items you pick are sent. Nothing else leaves Desk.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 20)
        } else {
            standardEmpty
        }
    }

    private var standardEmpty: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ask about your notes, have things sorted into folders, send events for your calendar and to-dos for your board, or tell it something to remember.")
                .foregroundStyle(.secondary)
            Text("It works in your Desk Library folder\(Self.libraryHint) and in Projects. It asks before removing anything.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 20)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $model.draft, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .focused($inputFocused)
                .onSubmit(send)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            if model.isWorking {
                Button("Stop", systemImage: "stop.circle.fill") { model.stop() }
                    .labelStyle(.iconOnly)
                    .font(.title2)
            } else {
                Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.selected == nil)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .buttonStyle(.plain)
        .padding(12)
    }

    /// Where to find the library, without the app's long internal path.
    static var libraryHint: String {
        #if os(iOS)
        " (Files → On My iPhone → Desk)"
        #else
        ""
        #endif
    }

    private func send() {
        guard !model.isWorking else { return }
        model.send(model.draft, sharing: sharing?() ?? [])
        model.draft = ""
        inputFocused = true
    }
}

private struct LineView: View {
    let line: AssistantLine
    @State private var showsMemories = false

    var body: some View {
        switch line.kind {
        case .user:
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(line.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.15)))
                    if !line.shared.isEmpty {
                        Label("Shared: " + line.shared.joined(separator: ", "), systemImage: "paperclip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if !line.memories.isEmpty {
                        Button { showsMemories.toggle() } label: {
                            Label("Used \(line.memories.count) memor\(line.memories.count == 1 ? "y" : "ies")", systemImage: "brain")
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if showsMemories {
                            Text(line.memories.map { "• \($0)" }.joined(separator: "\n"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        case .assistant:
            Text((try? AttributedString(markdown: line.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(line.text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            Text(line.text)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        case .error:
            Label(line.text, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
        }
    }
}

/// The models the assistant can use: add Claude, ChatGPT, Ollama (also on another machine,
/// e.g. over Tailscale), LM Studio or any OpenAI-compatible server.
struct AssistantSettingsView: View {
    @Bindable var model: AssistantModel
    @Environment(\.dismiss) private var dismiss
    @State private var editing: ProviderConfig?

    var body: some View {
        NavigationStack {
            Form {
                Section("Models") {
                    ForEach(model.providers) { config in
                        Button {
                            editing = config
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(config.name)
                                    Text("\(config.model.isEmpty ? "no model chosen" : config.model) · \(config.baseURL.absoluteString)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if config.id == model.selectedID { Image(systemName: "checkmark") }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Menu("Add a model") {
                        ForEach(ProviderKind.allCases, id: \.self) { kind in
                            Button(kind.displayName) { editing = ProviderConfig(kind: kind) }
                        }
                    }
                }
                Section {
                    Picker("Before changes", selection: $model.approval) {
                        Text("Ask before removing or overwriting").tag(ApprovalPolicy.askBeforeDestructive)
                        Text("Ask before any change").tag(ApprovalPolicy.askBeforeWrites)
                        Text("Never change anything (read only)").tag(ApprovalPolicy.readOnly)
                    }
                } footer: {
                    Text("Library: the “\(model.libraryURL.lastPathComponent)” folder in Desk's documents\(AssistantView.libraryHint).")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Assistant")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $editing) { config in
                ProviderEditor(model: model, config: config)
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 420)
        #endif
    }
}

private struct ProviderEditor: View {
    let model: AssistantModel
    @State var config: ProviderConfig
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var checkResult: String?
    @State private var foundModels: [String] = []
    @State private var checking = false
    @Environment(\.dismiss) private var dismiss

    init(model: AssistantModel, config: ProviderConfig) {
        self.model = model
        _config = State(initialValue: config)
        _baseURL = State(initialValue: config.baseURL.absoluteString)
    }

    private var isNew: Bool { !model.providers.contains { $0.id == config.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $config.name)
                    TextField("Server", text: $baseURL, prompt: Text(config.kind.defaultBaseURL.absoluteString))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    HStack {
                        TextField("Model", text: $config.model, prompt: Text("e.g. \(config.kind.defaultModel.isEmpty ? "the model's id" : config.kind.defaultModel)"))
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                        if !foundModels.isEmpty {
                            Menu("Pick") {
                                ForEach(foundModels, id: \.self) { id in Button(id) { config.model = id } }
                            }
                            .fixedSize()
                        }
                    }
                    SecureField(model.hasKey(config) ? "API key (saved; type to replace)" : (config.kind.needsAPIKey ? "API key" : "API key (optional)"), text: $apiKey)
                } footer: {
                    Text(hint)
                }
                Section {
                    Button(checking ? "Checking…" : "Check connection") { Task { await check() } }
                        .disabled(checking || URL(string: baseURL) == nil)
                    if let checkResult { Text(checkResult).font(.callout).foregroundStyle(.secondary) }
                }
                if !isNew {
                    Section {
                        Button("Remove this model", role: .destructive) {
                            model.remove(config.id)
                            dismiss()
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(config.kind.displayName)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") {
                        applyURL()
                        model.save(config, apiKey: apiKey.isEmpty ? nil : apiKey)
                        if isNew || model.selectedID == nil { model.selectedID = config.id }
                        dismiss()
                    }
                    .disabled(config.model.trimmingCharacters(in: .whitespaces).isEmpty || URL(string: baseURL) == nil)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 380)
        #endif
    }

    private var hint: String {
        switch config.kind {
        case .anthropic: "Your key from console.anthropic.com. Messages, and the files the assistant reads, are sent to Anthropic."
        case .openAI: "Your key from platform.openai.com. Messages, and the files the assistant reads, are sent to OpenAI."
        case .ollama: "Ollama on this device is http://localhost:11434/v1. For Ollama on another computer (e.g. your Mac mini over Tailscale), use its address, like http://100.101.102.103:11434/v1 or http://mac-mini:11434/v1, and start Ollama there with OLLAMA_HOST=0.0.0.0."
        case .lmStudio: "LM Studio's server is http://localhost:1234/v1 on the same computer. For another computer, turn on “Serve on Local Network” in LM Studio and use its address."
        case .openAICompatible: "Any server with an OpenAI-style /v1/chat/completions endpoint (llama.cpp, vLLM, Jan, OpenRouter…). The address ends in /v1."
        }
    }

    private func applyURL() {
        var text = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        if let url = URL(string: text) { config.baseURL = url }
    }

    private func check() async {
        applyURL()
        checking = true
        defer { checking = false }
        switch await model.check(config, apiKey: apiKey) {
        case .success(let models):
            foundModels = models
            checkResult = models.isEmpty ? "Connected, but the server lists no models." : "Connected. \(models.count) model\(models.count == 1 ? "" : "s") available."
            if config.model.isEmpty, let first = models.first { config.model = first }
        case .failure(let error):
            foundModels = []
            checkResult = error.localizedDescription
        }
    }
}
