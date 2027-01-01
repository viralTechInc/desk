import Foundation
import FoundationModels

/// The screen recap with Apple's on-device model: nothing leaves the Mac. Same conditions as
/// `AppleWeekAdvisor`. Its window is small, so it sees the numbers and only a few of the words.
struct AppleRecapModel: RecapModel {
    var name: String { "Apple Intelligence on this Mac" }
    var isLocal: Bool { true }
    var budget: Int { 5_500 }

    func write(_ digest: String) async throws -> RecapDraft {
        guard #available(macOS 26, *), SystemLanguageModel.default.isAvailable else { throw AdvisorError.unavailable }
        do {
            return try await Self.generate(digest)
        } catch let error where !(error is CancellationError) {
            // Words off a screen trip its filters, or don't fit, more often than the numbers
            // do: once more without them.
            guard let words = digest.range(of: "\nWORDS ON SCREEN\n") else { throw Failed() }
            do { return try await Self.generate(String(digest[..<words.lowerBound])) } catch { throw Failed() }
        }
    }

    struct Failed: LocalizedError {
        var errorDescription: String? { "Apple Intelligence couldn't write this recap. Try again, or pick another model in Settings → Screen." }
    }

    @available(macOS 26, *)
    private static func generate(_ digest: String) async throws -> RecapDraft {
        let session = LanguageModelSession(instructions: ScreenRecapWriter.system)
        let response = try await session.respond(
            to: "<log>\n\(digest)\n</log>\n\nThis was my day. Write its recap to me, as “you”, in \(ScreenRecapWriter.language).",
            generating: GeneratedRecap.self, options: GenerationOptions(temperature: 0.3))
        let ideas = response.content.automations.compactMap { ScreenRecapWriter.idea(title: $0.title, why: $0.why, how: $0.how) }
        return RecapDraft(summary: response.content.summary, ideas: ideas)
    }
}

@available(macOS 26, *)
@Generable
private struct GeneratedRecap {
    @Guide(description: "Three to five plain sentences that start with “You” and speak to the reader, about what the day went to, in order: the work with the most time first, then what was repeated.")
    var summary: String
    @Guide(description: "Repeated work a machine could take over, the biggest time savers first, each about different work. One good idea is enough. Empty when nothing repeats.", .maximumCount(4))
    var automations: [GeneratedIdea]
}

@available(macOS 26, *)
@Generable
private struct GeneratedIdea {
    @Guide(description: "One short line starting with a verb, naming the page or file it takes care of")
    var title: String
    @Guide(description: "What in the log shows it, naming the apps or pages, with a number of times copied from the log")
    var why: String
    @Guide(description: "One or two sentences on what to set up so the two apps or pages stay up to date without opening them by hand")
    var how: String
}
