import Foundation
import Observation

/// How a meeting is recorded: a plain transcript, or with an AI listening along.
enum MeetingMode: String, Codable, CaseIterable, Sendable {
    case recordOnly, copilot

    var label: String {
        switch self {
        case .recordOnly: "Just record"
        case .copilot: "Record with AI copilot"
        }
    }
}

/// What's written in the "new meeting" sheet before recording starts.
struct MeetingPlan: Identifiable, Equatable {
    let id = UUID()
    var title: String
    /// What the meeting is about, in my words. Saved with the meeting either way; the copilot
    /// also reads it.
    var about: String = ""
    var mode: MeetingMode = .recordOnly
    /// The language people speak in the meeting; the transcript and the copilot use it.
    var language: VoiceLanguage = .system
    /// Questions and instructions for the copilot written ahead of time, one per line
    /// ("Tell me if they mention pricing", "What's their budget?").
    var asks: String = ""
    /// The calendar event the transcript belongs to, when there is one.
    var eventIdentifier: String?

    var askList: [String] {
        asks.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "-•*")) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// One line in the copilot column.
struct CopilotLine: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Something I typed during the meeting.
        case mine
        /// Its answer to what I typed.
        case answer
        /// Something it noticed on its own, from what I asked it to watch for.
        case heads
        case error
    }
    let id = UUID()
    var kind: Kind
    var text: String
    /// Seconds into the meeting.
    var at: Double
}

/// The AI that listens along during a meeting. Every so often it reads the new part of the
/// transcript against what I told it before and during the meeting, and speaks up only when
/// something matters; anything I type is answered right away. One model behind it, from the
/// harness (the Chat page's choice).
@MainActor
@Observable
final class MeetingCopilot {
    let about: String
    /// What the meeting is spoken in ("French"); nil for English. The copilot writes in it.
    let language: String?
    /// What it watches for: written before the meeting, plus everything typed during it.
    private(set) var asks: [String]
    private(set) var lines: [CopilotLine] = []
    /// A request is out (the column shows it's thinking).
    private(set) var isThinking = false
    var modelName: String { "\(provider.info.name) (\(provider.info.model))" }

    @ObservationIgnored private let provider: any ModelProvider
    @ObservationIgnored private let transcript: @MainActor () -> String
    @ObservationIgnored private let elapsed: @MainActor () -> Double
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var inFlight = 0
    /// How much of the transcript (in characters) the last check had read.
    @ObservationIgnored private(set) var checkedLength = 0

    /// New words needed before another check is worth a request.
    static let minimumNewCharacters = 160

    init(about: String, asks: [String], provider: any ModelProvider, language: String? = nil,
         interval: Duration = .seconds(25),
         transcript: @escaping @MainActor () -> String,
         elapsed: @escaping @MainActor () -> Double) {
        self.about = about.trimmingCharacters(in: .whitespacesAndNewlines)
        self.asks = asks
        let language = language?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.language = language?.isEmpty == false && language?.lowercased() != "english" ? language : nil
        self.provider = provider
        self.interval = interval
        self.transcript = transcript
        self.elapsed = elapsed
    }

    func start() {
        loop?.cancel()
        loop = Task { [weak self, interval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.checkIfNeeded()
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Reads what was said since the last check, when enough was said and nothing else is
    /// waiting on the model.
    func checkIfNeeded() async {
        let text = transcript()
        guard inFlight == 0, text.count - checkedLength >= Self.minimumNewCharacters else { return }
        let newFrom = checkedLength
        checkedLength = text.count
        let request = ModelRequest(system: system,
                                   messages: [.user(Self.checkPrompt(about: about, asks: asks, transcript: text, newFrom: newFrom,
                                                                     budget: budget))],
                                   maxTokens: 600, effort: .low)
        guard let reply = await send(request), let heads = Self.parseCheck(reply) else { return }
        lines.append(CopilotLine(kind: .heads, text: heads, at: elapsed()))
    }

    /// Something typed during the meeting: answered now, and kept as something to watch for.
    func ask(_ text: String) async {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        lines.append(CopilotLine(kind: .mine, text: question, at: elapsed()))
        let earlier = asks
        asks.append(question)
        let transcript = transcript()
        let request = ModelRequest(system: system,
                                   messages: [.user(Self.askPrompt(about: about, asks: earlier, transcript: transcript,
                                                                   question: question, budget: budget))],
                                   maxTokens: 1_000, effort: .low)
        guard let reply = await send(request) else { return }
        // The answer covers what was said so far; the next check starts after it.
        checkedLength = max(checkedLength, transcript.count)
        lines.append(CopilotLine(kind: .answer, text: reply, at: elapsed()))
    }

    /// A few lines and action items once the meeting ends, for the saved notes. Nil when the
    /// model can't be reached (the notes keep what it said during the meeting).
    func summary(of finalTranscript: String) async -> String? {
        let text = finalTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let request = ModelRequest(system: system,
                                   messages: [.user(Self.summaryPrompt(about: about, asks: asks, transcript: text, budget: budget))],
                                   maxTokens: 1_500, effort: .low)
        let reply = await send(request, showErrors: false)
        return reply?.isEmpty == false ? reply : nil
    }

    /// What it said during the meeting, as saved with the transcript.
    var log: String {
        var out: [String] = []
        if !asks.isEmpty { out.append("Asked to watch for:\n" + asks.map { "- \($0)" }.joined(separator: "\n")) }
        let said = lines.filter { $0.kind != .error }.map { line in
            let who = line.kind == .mine ? "Me" : "Copilot"
            return "[\(TranscriptFormatter.clock(line.at))] \(who): \(line.text)"
        }
        if !said.isEmpty { out.append(said.joined(separator: "\n\n")) }
        return out.joined(separator: "\n\n")
    }

    private var budget: Int { max(4_000, provider.info.contextCharacters - 6_000) }

    private func send(_ request: ModelRequest, showErrors: Bool = true) async -> String? {
        inFlight += 1
        isThinking = true
        defer {
            inFlight -= 1
            isThinking = inFlight > 0
        }
        do {
            let response = try await provider.respond(to: request)
            return response.message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            if showErrors {
                // One error line at a time, not one per check.
                if lines.last?.kind != .error {
                    lines.append(CopilotLine(kind: .error, text: error.localizedDescription, at: elapsed()))
                }
            }
            return nil
        }
    }

    // MARK: Prompts (pure, so they're tested without a model)

    static let quietReply = "NOTHING"

    static let systemPrompt = """
        You are a meeting copilot. You listen to a live meeting through its transcript and help \
        the person you work for ("Me" in the transcript; "Them" is everyone else on the call). \
        They read you in a small panel while they talk, so be brief: one to three short sentences, \
        plain text, no headings, no preamble. The transcript is live speech recognition: expect \
        misheard words and fix them silently when the meaning is clear.
        """

    /// The system prompt for a meeting held in `language` (nil: English). The quiet reply
    /// stays the English word so it can be recognised whatever the meeting's language.
    static func systemPrompt(language: String?) -> String {
        guard let language else { return systemPrompt }
        return systemPrompt + """
            \nThe meeting is held in \(language), and the transcript is in \(language). Write everything \
            you say in \(language), including the notes after the meeting; keep names, numbers and quotes \
            as they were said. The one exception: when there is nothing to say, reply with exactly \(quietReply).
            """
    }

    private var system: String { Self.systemPrompt(language: language) }

    static func checkPrompt(about: String, asks: [String], transcript: String, newFrom: Int, budget: Int) -> String {
        let (earlier, new) = split(transcript, at: newFrom, budget: budget)
        var out = header(about: about, asks: asks)
        if !earlier.isEmpty { out += "<earlier>\n\(earlier)\n</earlier>\n\n" }
        out += "<new>\n\(new)\n</new>\n\n"
        out += asks.isEmpty
            ? "Read only the new part. If it holds a question to me that needs an answer I may not have, a commitment, a date, a number or a decision I should note, tell me in one or two sentences. Otherwise reply with exactly \(quietReply)."
            : "Read only the new part against what I asked you to watch for. If something in it answers one of my questions, or is something I asked to be told about, tell me now: say which, and what was said. Do not repeat what you already told me. If there is nothing new for me, reply with exactly \(quietReply)."
        return out
    }

    static func askPrompt(about: String, asks: [String], transcript: String, question: String, budget: Int) -> String {
        var out = header(about: about, asks: asks)
        let text = tail(transcript, budget: budget)
        out += text.isEmpty ? "Nothing has been said yet.\n\n" : "<transcript>\n\(text)\n</transcript>\n\n"
        out += "I just typed this to you during the meeting:\n<me>\n\(question)\n</me>\n\n"
        out += "Answer it now from the conversation so far, and from what you know when the conversation doesn't say. If it's something to watch for that hasn't come up yet, say so in a few words; you'll be asked again as the meeting goes on."
        return out
    }

    static func summaryPrompt(about: String, asks: [String], transcript: String, budget: Int) -> String {
        var out = header(about: about, asks: asks)
        out += "<transcript>\n\(tail(transcript, budget: budget))\n</transcript>\n\n"
        out += "The meeting is over. Write my notes: a short summary (two to four sentences), then the answers to what I asked you to watch for, then \"Next steps:\" with one line per action item and who owns it. Plain text, no Markdown headings."
        return out
    }

    /// The model's check reply, or nil when it had nothing to say.
    static func parseCheck(_ reply: String) -> String? {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = text.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces)).uppercased()
        if text.isEmpty || bare == quietReply || bare.hasPrefix(quietReply + " ") && text.count < 40 { return nil }
        return text
    }

    private static func header(about: String, asks: [String]) -> String {
        var out = ""
        if !about.isEmpty { out += "What this meeting is about, in my words:\n<about>\n\(about)\n</about>\n\n" }
        if !asks.isEmpty { out += "What I asked you to watch for or answer:\n<asks>\n" + asks.map { "- \($0)" }.joined(separator: "\n") + "\n</asks>\n\n" }
        return out
    }

    /// The transcript cut at `newFrom` characters, the earlier part trimmed from the front so
    /// both fit in `budget` characters (the new part always kept whole when it fits).
    static func split(_ transcript: String, at newFrom: Int, budget: Int) -> (earlier: String, new: String) {
        let cut = transcript.index(transcript.startIndex, offsetBy: min(max(0, newFrom), transcript.count))
        let new = tail(String(transcript[cut...]), budget: budget)
        let earlier = tail(String(transcript[..<cut]), budget: max(0, budget - new.count))
        return (earlier.trimmingCharacters(in: .whitespacesAndNewlines), new.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The end of `text` that fits in `budget` characters, marked when the start was cut.
    static func tail(_ text: String, budget: Int) -> String {
        guard text.count > budget else { return text }
        guard budget > 40 else { return "" }
        return "(…earlier part cut…)\n" + String(text.suffix(budget - 22))
    }
}
