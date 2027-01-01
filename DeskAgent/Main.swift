import Foundation

// desk-agent: the Desk assistant in a terminal, on any model, working on a library folder.
//
//   desk-agent [options] [prompt…]      one prompt, or a conversation when no prompt is given
//
//   --provider claude|openai|ollama|lmstudio|custom   (default: claude when ANTHROPIC_API_KEY is set, else ollama)
//   --model <id>          the model (defaults: claude-opus-5-5, qwen3-vl on Ollama)
//   --base-url <url>      the server, for ollama/lmstudio/custom (e.g. http://mac-mini.local:11434/v1)
//   --library <folder>    the folder to work in (default ~/Desk Library)
//   --image <file>        attach an image to the first prompt (repeatable)
//   --read-only           offer only the tools that change nothing
//   --yes                 allow deletes and overwrites without asking
//
// Keys come from the environment: ANTHROPIC_API_KEY, OPENAI_API_KEY, or DESK_AGENT_API_KEY
// for a custom server. Local models need none.

@main
enum DeskAgentCommand {
    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        let env = ProcessInfo.processInfo.environment
        var kind: ProviderKind = env["ANTHROPIC_API_KEY"] != nil ? .anthropic : .ollama
        var model: String?
        var baseURL: URL?
        var library = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desk Library", isDirectory: true)
        var images: [ImageInput] = []
        var options = AgentOptions()
        var autoApprove = false
        var prompt: [String] = []

        func value() -> String {
            guard !args.isEmpty else { fail("A value is missing after the last option.") }
            return args.removeFirst()
        }

        while !args.isEmpty {
            let arg = args.removeFirst()
            switch arg {
            case "--provider":
                switch value().lowercased() {
                case "claude", "anthropic": kind = .anthropic
                case "openai", "chatgpt": kind = .openAI
                case "ollama": kind = .ollama
                case "lmstudio", "lm-studio": kind = .lmStudio
                case "custom", "openai-compatible": kind = .openAICompatible
                case let other: fail("Unknown provider “\(other)”.")
                }
            case "--model": model = value()
            case "--base-url":
                guard let url = URL(string: value()) else { fail("That base URL is not a URL.") }
                baseURL = url
            case "--library": library = URL(fileURLWithPath: (value() as NSString).expandingTildeInPath, isDirectory: true)
            case "--image":
                let url = URL(fileURLWithPath: (value() as NSString).expandingTildeInPath)
                guard let mime = ImageInput.mimeType(forExtension: url.pathExtension), let data = try? Data(contentsOf: url) else {
                    fail("Cannot read \(url.path) as an image (jpg, png, gif, webp).")
                }
                images.append(ImageInput(data: data, mimeType: mime))
            case "--read-only": options.approval = .readOnly
            case "--yes": autoApprove = true
            case "-h", "--help", "help":
                print("usage: desk-agent [--provider claude|openai|ollama|lmstudio|custom] [--model id] [--base-url url] [--library folder] [--image file] [--read-only] [--yes] [prompt…]")
                exit(0)
            default: prompt.append(arg)
            }
        }

        let config = ProviderConfig(kind: kind, baseURL: baseURL, model: model)
        let key: String?
        switch kind {
        case .anthropic: key = env["ANTHROPIC_API_KEY"]
        case .openAI: key = env["OPENAI_API_KEY"]
        default: key = env["DESK_AGENT_API_KEY"]
        }
        if kind.needsAPIKey, key == nil { fail("Set \(kind == .anthropic ? "ANTHROPIC_API_KEY" : "OPENAI_API_KEY") first.") }
        if config.model.isEmpty { fail("Say which model with --model.") }
        let provider = ProviderFactory.make(config, apiKey: key)

        let workspace = LibraryWorkspace(root: library)
        do {
            try workspace.prepare()
            try MemoryStore(root: workspace.root).adoptNote(of: workspace)
        } catch { fail("Cannot use \(library.path): \(error.localizedDescription)") }
        if options.effort != nil, kind != .anthropic { options.effort = nil }

        let allowAll = autoApprove
        let approver: ToolApprover = { call, _ in
            if allowAll { return true }
            let question = "\nAllow \(call.name) \(call.arguments.jsonString())? [y/N] "
            FileHandle.standardError.write(Data(question.utf8))
            return (readLine() ?? "").lowercased().hasPrefix("y")
        }
        let session = AgentSession(provider: provider, system: AssistantPrompt.system(extra: AssistantPrompt.searchingMemory), tools: workspace.tools(canSeeImages: provider.info.supportsImages),
                                   options: options, approver: approver)
        let where_ = provider.info.isLocal ? "on your own machine" : "sent to \(provider.info.name)"
        log("desk-agent · \(provider.info.name) · \(provider.info.model) · library \(library.path) · requests are \(where_)")

        if !prompt.isEmpty {
            await turn(session, prompt.joined(separator: " "), images: images)
            return
        }
        log("Type a message; an empty line or Ctrl-D ends.")
        var first = true
        while true {
            FileHandle.standardError.write(Data("\n› ".utf8))
            guard let line = readLine(), !line.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            await turn(session, line, images: first ? images : [])
            first = false
        }
    }

    static func turn(_ session: AgentSession, _ text: String, images: [ImageInput]) async {
        do {
            let result = try await session.send(text, images: images) { event in
                switch event {
                case .text(let t): print("\n" + t)
                case .toolStarted(let call): log("  → \(call.name) \(call.arguments.jsonString().prefix(160))")
                case .toolFinished(_, let result) where result.isError: log("    ✗ \(result.text.prefix(200))")
                case .toolDenied(let call): log("    ✗ not allowed: \(call.name)")
                default: break
                }
            }
            log("(\(result.steps) step\(result.steps == 1 ? "" : "s"), \(result.toolCalls) tool call\(result.toolCalls == 1 ? "" : "s"), \(result.usage.inputTokens) in / \(result.usage.outputTokens) out tokens)")
        } catch {
            log("Error: \(error.localizedDescription)")
        }
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func fail(_ message: String) -> Never {
        log(message)
        exit(1)
    }
}
