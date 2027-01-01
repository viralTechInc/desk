import Foundation

/// The day in numbers. Worked out here from the stretches of time, with no model.
struct ScreenStats: Hashable, Sendable {
    struct WindowUse: Hashable, Sendable, Identifiable {
        var title: String
        var seconds: TimeInterval
        /// How many separate times it came to the front.
        var visits: Int
        var id: String { title }
    }

    struct AppUse: Hashable, Sendable, Identifiable {
        var name: String
        var seconds: TimeInterval
        var windows: [WindowUse]
        var id: String { name }
    }

    /// Going back and forth between two apps: often copying from one to the other.
    struct Bounce: Hashable, Sendable {
        var first: String
        var second: String
        var times: Int
    }

    /// A run in one app, for the strip across the day.
    struct Run: Hashable, Sendable {
        var app: String?
        var start: Date
        var end: Date
        var seconds: TimeInterval { end.timeIntervalSince(start) }
    }

    /// Time at the Mac, private time included.
    var total: TimeInterval = 0
    var privateTime: TimeInterval = 0
    var apps: [AppUse] = []
    var switches = 0
    var longest: Run?
    var bounces: [Bounce] = []
    var runs: [Run] = []

    init(_ spans: [ScreenSpan]) {
        let spans = spans.filter { $0.seconds > 0 }
        var seconds: [String: TimeInterval] = [:]
        var windows: [String: [String: WindowUse]] = [:]
        var previous: ScreenSpan?
        var pairs: [[String]: Int] = [:]
        for span in spans {
            total += span.seconds
            let follows = previous.map { span.start.timeIntervalSince($0.end) <= ScreenLog.maxGap } ?? false
            if let app = span.app {
                seconds[app, default: 0] += span.seconds
                if let title = span.title {
                    var use = windows[app]?[title] ?? WindowUse(title: title, seconds: 0, visits: 0)
                    use.seconds += span.seconds
                    use.visits += 1
                    windows[app, default: [:]][title] = use
                }
            } else {
                privateTime += span.seconds
            }
            if follows, let previous, previous.app != span.app {
                switches += 1
                if let a = previous.app, let b = span.app { pairs[[a, b].sorted(), default: 0] += 1 }
            }
            if follows, let last = runs.indices.last, runs[last].app == span.app {
                runs[last].end = span.end
            } else {
                runs.append(Run(app: span.app, start: span.start, end: span.end))
            }
            previous = span
        }
        apps = seconds.map { name, time in
            AppUse(name: name, seconds: time, windows: (windows[name] ?? [:]).values.sorted { ($0.seconds, $1.title) > ($1.seconds, $0.title) })
        }.sorted { ($0.seconds, $1.name) > ($1.seconds, $0.name) }
        longest = runs.filter { $0.app != nil }.max { $0.seconds < $1.seconds }
        bounces = pairs.filter { $0.value >= 6 }.map { Bounce(first: $0.key[0], second: $0.key[1], times: $0.value) }
            .sorted { ($0.times, $1.first) > ($1.times, $0.first) }
    }

    /// "2 hr 5 min"; anything short of a minute is "under 1 min".
    static func time(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "under 1 min" : TimeFormat.duration(Int(seconds / 60))
    }
}
