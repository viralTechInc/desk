import Foundation

/// Where an imported item came from.
enum ImportSource: String, Codable, Sendable, CaseIterable {
    case claude, chatGPT, notes, images

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .chatGPT: "ChatGPT"
        case .notes: "Notes"
        case .images: "Pictures"
        }
    }
}

enum ImportKind: String, Codable, Sendable {
    /// A chat with an assistant.
    case conversation
    /// What an assistant remembered about you, or your custom instructions.
    case memory
    /// A Claude project (its description, instructions and documents).
    case project
    case note
    case image
}

struct ImportedTurn: Codable, Hashable, Sendable {
    enum Speaker: String, Codable, Sendable { case me, assistant }
    var speaker: Speaker
    var text: String
}

/// One thing read from an export or a folder, before condensing.
struct ImportedItem: Codable, Hashable, Sendable, Identifiable {
    /// Stable across re-imports of the same export: "claude:<uuid>", "chatgpt:<id>",
    /// "file:<path>", so an item is never brought in twice.
    var id: String
    var source: ImportSource
    var kind: ImportKind
    var title: String
    var date: Date?
    /// The conversation, for chats; empty otherwise.
    var turns: [ImportedTurn] = []
    /// The text, for notes, memories and projects.
    var body: String = ""
    /// For pictures: the path inside the container it was read from.
    var assetPath: String?
    /// Names of files attached to a conversation, and paths of pictures found for it.
    var attachments: [String] = []

    /// Everything readable in one string, speakers marked.
    var fullText: String {
        if turns.isEmpty { return body }
        let chat = turns.map { "\($0.speaker == .me ? "Me" : "Assistant"): \($0.text)" }.joined(separator: "\n\n")
        return body.isEmpty ? chat : body + "\n\n" + chat
    }

    /// The text that counts for spotting duplicates: lowercased, whitespace collapsed.
    var normalizedText: String {
        // The title is left out: the same chat or note often has another name elsewhere.
        if kind == .image { return TextTools.normalize(assetPath ?? title) }
        let text = TextTools.normalize(fullText)
        return text.isEmpty ? TextTools.normalize(title) : text
    }

    var isEmpty: Bool {
        kind != .image && fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Small text helpers shared by the parsers, the condenser and the organizer. Stable hashes
/// (FNV-1a) rather than `Hasher`, which changes every launch.
enum TextTools {
    static func normalize(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func fnv1a(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in bytes {
            hash ^= UInt64(b)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    static func fnv1a(_ text: String) -> UInt64 { fnv1a(text.utf8) }

    /// Words of three letters or more, lowercased, with common words left out.
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
    }

    /// A 64-bit SimHash of the word set: near-identical texts land a few bits apart.
    static func simhash(_ text: String) -> UInt64 {
        var weights = [Int](repeating: 0, count: 64)
        let tokens = text.split(whereSeparator: { $0.isWhitespace })
        guard tokens.count >= 3 else { return fnv1a(text) }
        // Word trigrams, so word order counts as well as the vocabulary.
        for i in 0..<(tokens.count - 2) {
            let h = fnv1a("\(tokens[i]) \(tokens[i + 1]) \(tokens[i + 2])")
            for bit in 0..<64 {
                weights[bit] += (h >> UInt64(bit)) & 1 == 1 ? 1 : -1
            }
        }
        var result: UInt64 = 0
        for bit in 0..<64 where weights[bit] > 0 { result |= 1 << UInt64(bit) }
        return result
    }

    static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// At most `limit` characters, cut at a word where possible, with an ellipsis when cut.
    static func clip(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let cut = trimmed.prefix(limit)
        if let space = cut.lastIndex(where: { $0.isWhitespace }), cut.distance(from: cut.startIndex, to: space) > limit / 2 {
            return String(cut[..<space]) + "…"
        }
        return String(cut) + "…"
    }

    /// Sentences, roughly: split after . ! ? and at line breaks.
    static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in text {
            if ch == "\n" {
                let s = current.trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { out.append(s) }
                current = ""
                continue
            }
            current.append(ch)
            if ch == "." || ch == "!" || ch == "?" {
                let s = current.trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { out.append(s) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { out.append(rest) }
        return out
    }

    /// HTML to plain text: tags dropped, block tags become line breaks, common entities decoded.
    static func plainText(fromHTML html: String) -> String {
        var text = html
        for pattern in ["<script[\\s\\S]*?</script>", "<style[\\s\\S]*?</style>"] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        text = text.replacingOccurrences(of: "<(br|/p|/div|/li|/h[1-6]|/tr)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, value) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&amp;": "&"] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let stopWords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "your", "with", "this", "that", "have", "has", "had",
        "was", "were", "will", "would", "can", "could", "should", "what", "when", "where", "which", "who", "how",
        "why", "from", "into", "about", "there", "their", "they", "them", "then", "than", "these", "those", "its",
        "it's", "i'm", "our", "out", "all", "any", "some", "more", "most", "other", "such", "only", "own", "same",
        "very", "just", "also", "like", "one", "two", "get", "got", "make", "made", "use", "using", "used", "want",
        "need", "know", "think", "here", "well", "way", "does", "did", "doing", "done", "been", "being", "each",
        "may", "might", "must", "let", "see", "yes", "now", "new", "good", "sure", "thanks", "thank", "please",
        "help", "something", "anything", "really", "much", "many", "because", "over", "after", "before",
        "while", "between", "both", "few", "him", "her", "his", "she", "himself", "herself", "myself", "yourself",
        "i've", "you're", "don't", "doesn't", "isn't", "can't", "won't", "it", "is", "be", "to", "of", "in", "on",
        "les", "des", "une", "est", "pour", "que", "qui", "dans", "avec", "pas", "sur", "par", "mais", "plus",
        "comme", "son", "ses", "aux", "elle", "nous", "vous", "ils", "être", "avoir", "fait", "faire", "cette",
    ]
}
