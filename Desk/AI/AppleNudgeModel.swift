import Foundation
import FoundationModels

/// The background check with Apple's on-device model: nothing leaves the Mac. Same conditions
/// as `AppleWeekAdvisor`; its window is small, so it sees the nearest and newest things only.
struct AppleNudgeModel: NudgeModel {
    var name: String { "Apple Intelligence on this Mac" }
    var isLocal: Bool { true }
    var budget: Int { 5_500 }

    struct Failed: LocalizedError {
        var errorDescription: String? { "Apple Intelligence couldn't finish this check. Desk will try again at the next one." }
    }

    func look(at digest: String) async throws -> [RawNudge] {
        guard #available(macOS 26, *), SystemLanguageModel.default.isAvailable else { throw AdvisorError.unavailable }
        do {
            let session = LanguageModelSession(instructions: NudgeWriter.system)
            let response = try await session.respond(
                to: "<desk>\n\(digest)\n</desk>\n\nWhat should I be asked, if anything? Write in \(ScreenRecapWriter.language).",
                generating: GeneratedNudges.self, options: GenerationOptions(temperature: 0.2))
            return response.content.suggestions.map {
                RawNudge(action: $0.action, text: $0.text, day: $0.day, start: $0.start, end: $0.end, from: $0.from, why: $0.why)
            }
        } catch let error where !(error is CancellationError) {
            throw Failed()
        }
    }
}

@available(macOS 26, *)
@Generable
private struct GeneratedNudges {
    @Guide(description: "What is worth asking, the most important first. Empty when nothing was missed, which is usual.", .maximumCount(3))
    var suggestions: [GeneratedNudge]
}

@available(macOS 26, *)
@Generable
private struct GeneratedNudge {
    @Guide(description: "One short sentence to “you” with the fact in the planner it rests on")
    var why: String
    @Guide(description: "The label it comes from, such as M1, T2 or R1; empty when there is none")
    var from: String
    @Guide(description: "todo adds a new to-do, event puts something on the calendar, plan puts an existing to-do on a day", .anyOf(["todo", "event", "plan"]))
    var action: String
    @Guide(description: "The to-do, starting with a verb, or the event's name, in a few words")
    var text: String
    @Guide(description: "The day as YYYY-MM-DD")
    var day: String
    @Guide(description: "For an event, the start as HH:MM on a 24-hour clock; otherwise empty")
    var start: String
    @Guide(description: "For an event, the end as HH:MM on a 24-hour clock; otherwise empty")
    var end: String
}
