import Foundation

/// Finds memories by the words they share with a question or a message, rare words counting
/// more. What shares no word (an allergy, for a question about dinner) is found by the model
/// itself, which knows what to ask `memory_search` for; Apple's built-in sentence embeddings
/// were tried for it and put unrelated facts first.
public struct MemorySearch: Sendable {
    static let threshold = 0.25

    /// The facts that fit `query`, best first.
    func rank(_ query: String, in facts: [MemoryFact]) -> [(fact: MemoryFact, score: Double)] {
        let asked = Self.terms(query)
        guard !facts.isEmpty, !asked.isEmpty else { return [] }
        let documents = facts.map { Self.terms($0.text + " " + $0.subject) }
        let total = Double(facts.count)

        var scores = [Double](repeating: 0, count: facts.count)
        for term in asked {
            let hits = documents.map { $0.reduce(0) { max($0, Self.match(term, $1)) } }
            let found = Double(hits.filter { $0 > 0 }.count)
            guard found > 0 else { continue }
            // 1 for a word in a single memory, towards 0 for one that is in all of them.
            let rarity = facts.count < 10 ? 1 : log(1 + (total - found + 0.5) / (found + 0.5)) / log(1 + (total - 0.5) / 1.5)
            for i in hits.indices { scores[i] += hits[i] * rarity }
        }

        return facts.indices.map { (facts[$0], scores[$0]) }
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

    /// Words that say nothing about the subject, in English and French (accents removed).
    static let stopWords: Set<String> = Set("""
        a about after all also am an and any are as at be because been before but by can could did do does doing don for from \
        get go going got had has have he her here hers him his how i if in into is it its just know let like ll make me more most my \
        need no not now of on one or our out over please re really s say she should so some t tell than that the their them then there \
        these they thing things this those to too up us ve very want was we were what when where which who why will with works would you your \
        au aux avec ce ces cet cette ca car comme dans de des du elle elles en est et etre eu fait faire il ils j je l la le les leur leurs lui \
        m ma mais me mes moi mon n ne nos notre nous on ou par pas plus pour qu quand que quel quelle qui quoi sa sans se ses si son sont \
        suis sur te tes toi ton tu un une va vais veux vos votre vous y ai as avoir c d peux peut
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
