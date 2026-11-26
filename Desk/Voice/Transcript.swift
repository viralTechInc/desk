import Foundation

/// Who said a stretch of a meeting: my microphone, or the Mac's own audio (the call).
enum Speaker: String, Codable, Sendable {
    case me, them

    var label: String {
        switch self {
        case .me: "Me"
        case .them: "Them"
        }
    }
}

/// One finalized stretch of speech, timed in seconds from the start of the recording.
struct TranscriptSegment: Equatable, Sendable {
    var speaker: Speaker
    var start: Double
    var end: Double
    var text: String
}

/// Turns the two speech streams of a meeting into one readable transcript. Pure, so it is
/// tested without audio.
enum TranscriptFormatter {
    /// Consecutive segments from the same speaker closer than this are one turn.
    static let joinGap: Double = 4

    /// Chronological turns: sorted by start time, same-speaker neighbours joined.
    static func turns(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let sorted = segments
            .map { s in var s = s; s.text = s.text.trimmingCharacters(in: .whitespacesAndNewlines); return s }
            .filter { !$0.text.isEmpty }
            .enumerated()
            .sorted { a, b in a.element.start == b.element.start ? a.offset < b.offset : a.element.start < b.element.start }
            .map(\.element)
        var out: [TranscriptSegment] = []
        for s in sorted {
            if var last = out.last, last.speaker == s.speaker, s.start - last.end <= joinGap {
                last.text += " " + s.text
                last.end = max(last.end, s.end)
                out[out.count - 1] = last
            } else {
                out.append(s)
            }
        }
        return out
    }

    /// "[mm:ss] Me: …" lines, a blank line between turns. With only one voice in the whole
    /// recording the speaker labels are dropped (they'd carry no information).
    static func text(_ segments: [TranscriptSegment]) -> String {
        let turns = turns(segments)
        let labelled = Set(turns.map(\.speaker)).count > 1
        return turns.map { t in
            let stamp = "[\(clock(t.start))]"
            return labelled ? "\(stamp) \(t.speaker.label): \(t.text)" : "\(stamp) \(t.text)"
        }
        .joined(separator: "\n\n")
    }

    /// 0:07, 12:30, 1:02:05.
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Joins dictated pieces into one message: single spaces, no stray whitespace.
    static func joinDictation(_ pieces: [String]) -> String {
        pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
