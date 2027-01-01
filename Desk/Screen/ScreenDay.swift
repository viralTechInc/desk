import Foundation

/// One stretch of time in one window. The words read off it stay with it until they're
/// forgotten; a stretch in a private app or window carries nothing but its times.
struct ScreenSpan: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var start: Date
    var end: Date
    /// The app's name; nil for a private stretch.
    var app: String?
    var bundleID: String?
    /// The window it was in, while that window exists (to clear it if it turns out private).
    var window: UInt32?
    var title: String?
    var text: String?

    var seconds: TimeInterval { max(0, end.timeIntervalSince(start)) }
    var isPrivate: Bool { app == nil }

    /// Keeps the times and drops everything that says what it was.
    mutating func makePrivate() {
        app = nil
        bundleID = nil
        window = nil
        title = nil
        text = nil
    }
}

/// Something in the day a machine could do, as the model put it.
struct AutomationIdea: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var title: String
    /// What in the day points to it.
    var why: String
    /// How it could be set up.
    var how: String
    /// Already made into a to-do.
    var isAdded = false
}

/// What a model wrote about a day.
struct DayRecap: Codable, Hashable, Sendable {
    var summary: String
    var ideas: [AutomationIdea]
    var writtenAt: Date
    var model: String
    /// Written on this Mac or the local network; false when a cloud model wrote it.
    var isLocal: Bool
    /// How much of the day there was when it was written, in seconds on screen.
    var covered: TimeInterval
}

/// Everything kept about one day on screen: one file per day.
struct ScreenDay: Codable, Hashable, Sendable {
    var date: LocalDate
    var spans: [ScreenSpan] = []
    var recap: DayRecap?

    /// Forgets window titles and words, keeping the time per app and the recap.
    mutating func forgetDetails() {
        for i in spans.indices {
            spans[i].title = nil
            spans[i].text = nil
            spans[i].window = nil
        }
    }

    var hasDetails: Bool { spans.contains { $0.title != nil || $0.text != nil } }
}

/// What is in front right now.
struct ScreenGlance: Hashable, Sendable {
    var app: String
    var bundleID: String?
    var pid: Int32 = 0
    var window: UInt32?
    var title: String?
}

/// Turns a glance every few seconds into stretches of time.
struct ScreenLog: Sendable {
    /// Longer than this between two glances (the Mac slept, Desk was closed) and the time in
    /// between is nobody's.
    static let maxGap: TimeInterval = 45
    /// Words kept per stretch.
    static let maxText = 3_000

    private(set) var spans: [ScreenSpan]
    /// Set by a pause or a break, so the next glance starts afresh instead of filling the gap.
    private var isBroken = true

    init(spans: [ScreenSpan] = []) { self.spans = spans }

    /// The time since the last glance goes to what was in front then. `glance` nil means private.
    mutating func note(_ glance: ScreenGlance?, at now: Date) {
        if !isBroken, let last = spans.indices.last {
            let gap = now.timeIntervalSince(spans[last].end)
            if gap >= 0, gap <= Self.maxGap {
                spans[last].end = now
                let s = spans[last]
                if let glance { if s.app == glance.app, s.bundleID == glance.bundleID, s.title == glance.title { return } }
                else if s.isPrivate { return }
            }
        }
        isBroken = false
        // A window only glanced at for no time at all is not worth a line.
        if let last = spans.last, last.seconds == 0 { spans.removeLast() }
        spans.append(ScreenSpan(start: now, end: now, app: glance?.app, bundleID: glance?.bundleID,
                                window: glance?.window, title: glance?.title))
    }

    /// Recording stops here for now.
    mutating func pause() { isBroken = true }

    /// Nobody has touched the Mac since `since`: what was counted after it is taken back.
    mutating func away(since: Date) {
        isBroken = true
        while let last = spans.last, last.start >= since { spans.removeLast() }
        if let last = spans.indices.last, spans[last].end > since { spans[last].end = since }
    }

    /// Adds the lines not already read in that stretch.
    mutating func add(_ text: String, to id: UUID) {
        guard let i = spans.lastIndex(where: { $0.id == id }), !spans[i].isPrivate else { return }
        let old = spans[i].text ?? ""
        let known = Set(old.split(separator: "\n"))
        let new = text.split(separator: "\n").filter { !known.contains($0) }
        guard !new.isEmpty else { return }
        spans[i].text = String(([old].filter { !$0.isEmpty } + [new.joined(separator: "\n")]).joined(separator: "\n").prefix(Self.maxText))
    }

    /// Clears everything known about the stretches that match.
    mutating func makePrivate(where matches: (ScreenSpan) -> Bool) {
        for i in spans.indices where matches(spans[i]) { spans[i].makePrivate() }
    }
}
