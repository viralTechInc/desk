import Foundation
import FoundationModels

/// The week check with Apple's on-device model: nothing leaves the Mac. Needs macOS 26+,
/// Apple silicon and Apple Intelligence turned on (same conditions as `TaskExtractor`).
/// The model's window is small, so the context is kept compact and only the last few
/// turns of the conversation travel with each question.
struct AppleWeekAdvisor: WeekAdvisor {
    var displayName: String { "Apple Intelligence on this Mac" }
    var isCloud: Bool { false }

    @MainActor
    static var isAvailable: Bool {
        if #available(macOS 26, *) { return SystemLanguageModel.default.isAvailable }
        return false
    }

    func advise(context: WeekPlanContext, transcript: [AdvisorTurn]) async throws -> WeekAdvice {
        guard #available(macOS 26, *) else { throw AdvisorError.unavailable }
        switch SystemLanguageModel.default.availability {
        case .available: break
        case .unavailable: throw AdvisorError.unavailable
        }
        var prompt = context.rendered(limit: 3_200)
        let recent = transcript.suffix(6)
        if !recent.isEmpty {
            prompt += "\n\nConversation so far:\n" + recent.map { turn in
                "\(turn.role == .user ? "Me" : "You"): \(String(turn.text.prefix(400)))"
            }.joined(separator: "\n")
        }
        prompt += transcript.last?.role == .user ? "\n\nAnswer my last message." : "\n\nCheck the plan for the coming week."
        let session = LanguageModelSession(instructions: AdvisorPrompts.role)
        do {
            let response = try await session.respond(
                to: prompt, generating: GeneratedWeekAdvice.self, options: GenerationOptions(temperature: 0.4))
            let raw = response.content.suggestions.map {
                RawSuggestion(date: $0.date, start: $0.start, end: $0.end, title: $0.title, category: $0.category, reason: $0.reason)
            }
            return WeekAdvice.make(message: response.content.message, raw: raw, context: context)
        } catch {
            throw Self.failure(for: error)
        }
    }

    @available(macOS 26, *)
    private static func failure(for error: Error) -> Error {
        if error is CancellationError || error is AdvisorError { return error }
        if #available(macOS 27, *) {
            if let e = error as? LanguageModelError {
                switch e {
                case .contextSizeExceeded: return AdvisorError.tooLong
                case .guardrailViolation, .refusal: return AdvisorError.declined
                default: return AdvisorError.badReply
                }
            }
            if error is SystemLanguageModel.Error { return AdvisorError.unavailable }
        }
        if let e = error as? LanguageModelSession.GenerationError {
            switch e {
            case .exceededContextWindowSize: return AdvisorError.tooLong
            case .guardrailViolation, .refusal: return AdvisorError.declined
            case .assetsUnavailable: return AdvisorError.unavailable
            default: return AdvisorError.badReply
            }
        }
        return AdvisorError.badReply
    }
}

@available(macOS 26, *)
@Generable
private struct GeneratedWeekAdvice {
    @Guide(description: "Two to five sentences, in the person's language: what looks good, what is missing or too much, where the open time is.")
    var message: String
    @Guide(description: "Blocks worth adding, each inside a listed free slot. Empty when nothing should be added.", .maximumCount(5))
    var suggestions: [GeneratedSuggestion]
}

@available(macOS 26, *)
@Generable
private struct GeneratedSuggestion {
    @Guide(description: "The day, as yyyy-mm-dd, one of the planning week's days")
    var date: String
    @Guide(description: "Start time, 24-hour HH:MM")
    var start: String
    @Guide(description: "End time, 24-hour HH:MM, after the start")
    var end: String
    @Guide(description: "A short block title, at most six words")
    var title: String
    @Guide(description: "One of: work, personal, admin, relationships, fitness, ownProjects")
    var category: String
    @Guide(description: "Why this block, in one sentence")
    var reason: String
}
