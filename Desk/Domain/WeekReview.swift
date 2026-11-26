import Foundation

/// The end-of-week review: what the person wrote about the week that is ending, kept on that
/// week's page as JSON (like task lists, so adding it needed no schema change beyond a column).
/// The "looking ahead" answers are kept here too; the intentions and tasks they lead to are
/// written straight into the next week's page.
struct WeekReview: Codable, Hashable, Sendable {
    struct Question: Identifiable, Sendable {
        let id: String
        let prompt: String
        let hint: String
    }

    static let lookingBack: [Question] = [
        Question(id: "wins", prompt: "What went well?", hint: "Results, moments, habits that held."),
        Question(id: "friction", prompt: "What didn’t go as planned, and why?", hint: "Name the cause, not just the miss."),
        Question(id: "learned", prompt: "What did you learn about how you work?", hint: "Energy, focus, timing, people."),
        Question(id: "drop", prompt: "What should you stop, drop or hand off?", hint: "Commitments and meetings that don’t earn their place."),
    ]

    static let lookingAhead: [Question] = [
        Question(id: "focus", prompt: "What would make next week a success?", hint: "One or two outcomes, not everything."),
        Question(id: "schedule", prompt: "What should get time on the calendar?", hint: "Deep work, people, rest — anything that needs a block."),
    ]

    static let allQuestions = lookingBack + lookingAhead

    /// Answers by question id.
    var answers: [String: String] = [:]
    /// 1–5: how the week felt, energy-wise.
    var energy: Int?
    /// Set when the person pressed Done at the end of the review.
    var completedAt: Date?
    var updatedAt: Date

    init(answers: [String: String] = [:], energy: Int? = nil, completedAt: Date? = nil, updatedAt: Date = Date()) {
        self.answers = answers
        self.energy = energy
        self.completedAt = completedAt
        self.updatedAt = updatedAt
    }

    func answer(_ id: String) -> String { answers[id] ?? "" }

    mutating func setAnswer(_ text: String, for id: String, now: Date = Date()) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { answers[id] = nil } else { answers[id] = text }
        updatedAt = now
    }

    var isEmpty: Bool {
        answers.values.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && energy == nil && completedAt == nil
    }

    var isCompleted: Bool { completedAt != nil }

    // MARK: Storage

    var storageJSON: String? {
        guard !isEmpty, let data = try? Self.encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func fromStorage(_ json: String?) -> WeekReview? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(WeekReview.self, from: data)
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
