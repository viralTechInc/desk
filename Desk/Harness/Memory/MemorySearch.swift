import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Finds the memories that matter for a question or a message, on the device. Two signals are
/// added up: shared words (rare ones count more), and closeness in meaning from Apple's
/// built-in sentence embeddings, which finds "allergic to peanuts" for "what should I cook?".
public struct MemorySearch: Sendable {
    /// Distance in meaning from a query to each text, 0 (same) to 2; nil when it can't tell.
    typealias Meaning = @Sendable (_ query: String, _ texts: [String]) -> [Double?]

    let meaning: Meaning

    init(meaning: @escaping Meaning = MemoryMeaning.distances) { self.meaning = meaning }

    /// Meaning counts from this distance down, fully at `closeDistance`.
    static let farDistance = 1.05
    static let closeDistance = 0.55
    static let threshold = 0.25

    /// The facts that fit `query`, best first.
    func rank(_ query: String, in facts: [MemoryFact]) -> [(fact: MemoryFact, score: Double)] {
        let asked = Self.terms(query)
        guard !facts.isEmpty, !asked.isEmpty else { return [] }
        let documents = facts.map { Self.terms($0.text + " " + $0.subject) }
        let total = Double(facts.count)

        var lexical = [Double](repeating: 0, count: facts.count)
        for term in asked {
            let hits = documents.map { $0.reduce(0) { max($0, Self.match(term, $1)) } }
            let found = Double(hits.filter { $0 > 0 }.count)
            guard found > 0 else { continue }
            // 1 for a word in a single memory, towards 0 for one that is in all of them.
            let rarity = facts.count < 10 ? 1 : log(1 + (total - found + 0.5) / (found + 0.5)) / log(1 + (total - 0.5) / 1.5)
            for i in hits.indices { lexical[i] += hits[i] * rarity }
        }

        var near = [Double](repeating: 0, count: facts.count)
        let texts = facts.map(\.text)
        for sentence in Self.sentences(query) {
            for (i, distance) in meaning(sentence, texts).enumerated() {
                guard let distance else { continue }
                near[i] = max(near[i], min(1, max(0, (Self.farDistance - distance) / (Self.farDistance - Self.closeDistance))))
            }
        }

        return facts.indices.map { (facts[$0], lexical[$0] + near[$0]) }
            .filter { $0.1 >= Self.threshold }
            .sorted { $0.1 == $1.1 ? $0.0.lastChanged > $1.0.lastChanged : $0.1 > $1.1 }
    }

    /// The few memories to send along with a message: the best ones, within a size, leaving out
    /// those far behind the best.
    func recall(for message: String, in facts: [MemoryFact], limit: Int = 12, maxCharacters: Int = 3_000) -> [MemoryFact] {
        let ranked = rank(message, in: facts)
        guard let best = ranked.first?.score else { return [] }
        var left = maxCharacters
        var chosen: [MemoryFact] = []
        for (fact, score) in ranked.prefix(limit) where score >= best * 0.35 {
            left -= fact.text.count
            guard left >= 0 else { break }
            chosen.append(fact)
        }
        return chosen
    }

    /// Memories that say nearly the same as `text`: half the words or more, so that a short fact
    /// with one word changed (“Sister is Anne.” / “Sister is Annette.”) counts.
    static func similar(to text: String, in facts: [MemoryFact]) -> [MemoryFact] {
        let mine = terms(text)
        guard !mine.isEmpty else { return [] }
        return facts.filter { fact in
            let theirs = terms(fact.text)
            guard !theirs.isEmpty else { return false }
            let shared = mine.filter { term in theirs.contains { match(term, $0) > 0 } }.count
            return Double(shared) / Double(max(mine.count, theirs.count)) >= 0.5
        }
    }

    // MARK: Words

    static func terms(_ text: String) -> Set<String> {
        Set(MemoryText.words(text).filter { $0.count > 1 && !stopWords.contains($0) })
    }

    /// 1 for the same word, 0.6 for another form of it (allergy / allergic, meeting / meetings).
    static func match(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let shared = zip(a, b).prefix { $0 == $1 }.count
        let longest = max(a.count, b.count)
        if shared >= 3, longest - shared == 1, a.hasSuffix("s") != b.hasSuffix("s") { return 0.9 }
        return shared >= 5 && Double(shared) / Double(longest) >= 0.7 ? 0.6 : 0
    }

    /// The first few sentences of a message; a long paste has no single meaning to compare.
    static func sentences(_ text: String) -> [String] {
        text.split(whereSeparator: { ".!?\n".contains($0) })
            .map { String($0.trimmingCharacters(in: .whitespaces).prefix(300)) }
            .filter { !terms($0).isEmpty }.prefix(4).map { $0 }
    }

    /// Words that say nothing about the subject, in English and French (accents removed).
    static let stopWords: Set<String> = Set("""
        a about after all also am an and any are as at be because been before but by can could did do does doing don for from \
        get go going got had has have he her here hers him his how i if in into is it its just know let like ll make me more most my \
        need no not now of on one or our out over please re really s say she should so some t tell than that the their them then there \
        these they thing things this those to too up us ve very want was we were what when where which who why will with would you your \
        au aux avec ce ces cet cette ca car comme dans de des du elle elles en est et etre eu fait faire il ils j je l la le les leur leurs lui \
        m ma mais me mes moi mon n ne nos notre nous on ou par pas plus pour qu quand que quel quelle qui quoi sa sans se ses si son sont \
        suis sur te tes toi ton tu un une va vais veux vos votre vous y ai as avoir c d peux peut
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}

/// Closeness in meaning from the sentence embeddings that come with the system. Nothing leaves
/// the device. Without them (Linux, an unsupported language) search goes by words alone.
enum MemoryMeaning {
    #if canImport(NaturalLanguage)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var vectors: [String: [Double]] = [:]
    nonisolated(unsafe) private static var models: [NLLanguage: NLEmbedding] = [:]

    static func distances(_ query: String, _ texts: [String]) -> [Double?] {
        lock.withLock {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(query)
            var language = recognizer.dominantLanguage ?? .english
            if model(language) == nil { language = .english }
            guard let model = model(language), let asked = model.vector(for: query.lowercased()) else { return texts.map { _ in nil } }
            if vectors.count > 5_000 { vectors = [:] }
            return texts.map { text in
                let key = language.rawValue + "\u{1F}" + text
                let vector: [Double]
                if let known = vectors[key] { vector = known } else {
                    vector = model.vector(for: text.lowercased()) ?? []
                    vectors[key] = vector
                }
                return distance(asked, vector)
            }
        }
    }

    private static func model(_ language: NLLanguage) -> NLEmbedding? {
        if let known = models[language] { return known }
        let loaded = NLEmbedding.sentenceEmbedding(for: language)
        models[language] = loaded
        return loaded
    }

    /// √(2 − 2·cos), as `NLEmbedding.distance` measures it.
    private static func distance(_ a: [Double], _ b: [Double]) -> Double? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        var dot = 0.0, aa = 0.0, bb = 0.0
        for i in a.indices { dot += a[i] * b[i]; aa += a[i] * a[i]; bb += b[i] * b[i] }
        guard aa > 0, bb > 0 else { return nil }
        return max(0, 2 - 2 * dot / (aa * bb).squareRoot()).squareRoot()
    }
    #else
    static func distances(_ query: String, _ texts: [String]) -> [Double?] { texts.map { _ in nil } }
    #endif
}
