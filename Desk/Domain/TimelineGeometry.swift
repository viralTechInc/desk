import Foundation
import CoreGraphics

/// Maps minutes-from-midnight to vertical points and back. Shared by Day and Week.
struct TimelineGeometry: Equatable, Sendable {
    /// First rendered hour (inclusive).
    var startHour: Int
    /// Last rendered hour (exclusive end boundary, e.g. 22 renders through 22:00).
    var endHour: Int
    var hourHeight: CGFloat

    init(startHour: Int = 6, endHour: Int = 22, hourHeight: CGFloat = 64) {
        let s = min(max(startHour, 0), 23)
        let e = min(max(endHour, s + 1), 24)
        self.startHour = s
        self.endHour = e
        self.hourHeight = hourHeight
    }

    var startMinutes: Int { startHour * 60 }
    var endMinutes: Int { endHour * 60 }
    var totalHeight: CGFloat { CGFloat(endHour - startHour) * hourHeight }
    var hours: [Int] { Array(startHour...endHour) }
    var minuteHeight: CGFloat { hourHeight / 60 }

    func y(forMinutes minutes: Int) -> CGFloat {
        CGFloat(minutes - startMinutes) * minuteHeight
    }

    func minutes(forY y: CGFloat) -> Int {
        let raw = Int((y / minuteHeight).rounded(.down)) + startMinutes
        return min(max(raw, 0), TimeRules.dayMinutes)
    }

    func snappedMinutes(forY y: CGFloat) -> Int {
        min(max(TimeRules.snap(minutes(forY: y)), startMinutes), endMinutes)
    }

    func height(forDuration minutes: Int) -> CGFloat {
        CGFloat(minutes) * minuteHeight
    }

    /// Expands the rendered range so the given events are never hidden.
    func expanded<Item: TimelineItem>(toInclude events: [Item]) -> TimelineGeometry {
        var g = self
        for e in events {
            g.startHour = min(g.startHour, e.startMinutes / 60)
            g.endHour = max(g.endHour, Int((Double(e.endMinutes) / 60).rounded(.up)))
        }
        g.startHour = max(0, g.startHour)
        g.endHour = min(24, max(g.endHour, g.startHour + 1))
        return g
    }
}

/// Layout of one item within a single day column. Items that merely overlap share the width
/// in side-by-side columns; an item that sits entirely inside a longer one (a call inside
/// a "Work" block) keeps the full width and is drawn on top of it instead, inset a little
/// per nesting level, while the longer item becomes a band behind it.
struct LaidOutItem<Item: TimelineItem>: Identifiable, Equatable {
    let item: Item
    /// Zero-based column index within the overlap cluster.
    let column: Int
    /// Number of columns in the cluster.
    let columnCount: Int
    /// How many longer items fully contain this one (0 = top level).
    var depth: Int = 0
    /// Whether at least one other item sits entirely inside this one.
    var isContainer: Bool = false
    var id: String { item.id }

    /// Horizontal fraction of the column this item occupies.
    var xFraction: CGFloat { CGFloat(column) / CGFloat(columnCount) }
    var widthFraction: CGFloat { 1 / CGFloat(columnCount) }
}

typealias LaidOutEvent = LaidOutItem<EventOccurrence>

extension LaidOutItem where Item == EventOccurrence {
    var event: EventOccurrence { item }
}

enum OverlapLayout {
    /// Visual height for an item. Very short items are given `floor` so their label stays
    /// readable, but never so much that they cover the next item in the same lane: a
    /// 12:00–12:15 block followed by one at 12:15 keeps its true (thin) height instead.
    static func visualHeight<Item: TimelineItem>(
        of item: LaidOutItem<Item>, among items: [LaidOutItem<Item>],
        geometry: TimelineGeometry, floor: CGFloat, inset: CGFloat = 2
    ) -> CGFloat {
        let natural = geometry.height(forDuration: item.item.endMinutes - item.item.startMinutes) - inset
        guard natural < floor else { return natural }
        let nextStart = items.lazy
            .filter { other in
                other.id != item.id
                    && other.item.startMinutes >= item.item.endMinutes
                    && other.xFraction < item.xFraction + item.widthFraction
                    && item.xFraction < other.xFraction + other.widthFraction
            }
            .map(\.item.startMinutes)
            .min()
        guard let nextStart else { return max(natural, floor) }
        let room = geometry.y(forMinutes: nextStart) - geometry.y(forMinutes: item.item.startMinutes) - inset
        return max(natural, min(floor, room))
    }

    /// For an item with shorter items drawn on top of it (a call inside "Work"): the height
    /// left for its own label above the first of them, so the two labels never share the
    /// same spot. Zero when one of them starts with it; nil when nothing sits inside it.
    static func labelRoom<Item: TimelineItem>(
        of item: LaidOutItem<Item>, among items: [LaidOutItem<Item>], geometry: TimelineGeometry, gap: CGFloat = 2
    ) -> CGFloat? {
        guard item.isContainer else { return nil }
        let firstInside = items.lazy.filter { contains(item.item, $0.item) }.map(\.item.startMinutes).min()
        guard let firstInside else { return nil }
        return max(geometry.height(forDuration: firstInside - item.item.startMinutes) - gap, 0)
    }

    /// `a` fully contains `b`: same span or wider on both ends, and strictly longer (two
    /// items with identical times are peers, not a container and its content).
    static func contains<Item: TimelineItem>(_ a: Item, _ b: Item) -> Bool {
        a.id != b.id && a.startMinutes <= b.startMinutes && a.endMinutes >= b.endMinutes
            && (a.endMinutes - a.startMinutes) > (b.endMinutes - b.startMinutes)
    }

    /// Interval-graph column packing, with containment taken out of the picture: two items
    /// only compete for width when they overlap in time and neither contains the other.
    /// Items that transitively compete form a cluster, split greedily into the fewest
    /// columns. Contained items get their nesting `depth`; containers are flagged.
    static func layout<Item: TimelineItem>(_ items: [Item]) -> [LaidOutItem<Item>] {
        let sorted = items.sorted { a, b in
            if a.startMinutes != b.startMinutes { return a.startMinutes < b.startMinutes }
            if a.endMinutes != b.endMinutes { return a.endMinutes > b.endMinutes }
            return a.id < b.id
        }
        let n = sorted.count
        guard n > 0 else { return [] }

        var depth = [Int](repeating: 0, count: n)
        var isContainer = [Bool](repeating: false, count: n)
        for i in 0..<n {
            for j in 0..<n where i != j && contains(sorted[i], sorted[j]) {
                depth[j] += 1
                isContainer[i] = true
            }
        }
        func competes(_ i: Int, _ j: Int) -> Bool {
            sorted[i].startMinutes < sorted[j].endMinutes && sorted[j].startMinutes < sorted[i].endMinutes
                && !contains(sorted[i], sorted[j]) && !contains(sorted[j], sorted[i])
        }

        // Clusters: connected components of the "competes" graph.
        var cluster = [Int](repeating: -1, count: n)
        var clusterCount = 0
        for start in 0..<n where cluster[start] == -1 {
            var queue = [start]
            cluster[start] = clusterCount
            while let i = queue.popLast() {
                for j in 0..<n where cluster[j] == -1 && competes(i, j) {
                    cluster[j] = clusterCount
                    queue.append(j)
                }
            }
            clusterCount += 1
        }

        // Greedy colouring in start order: the lowest column no competing earlier item uses.
        var column = [Int](repeating: 0, count: n)
        var columns = [Int](repeating: 1, count: clusterCount)
        for i in 0..<n {
            var used: Set<Int> = []
            for j in 0..<i where cluster[j] == cluster[i] && competes(i, j) { used.insert(column[j]) }
            var c = 0
            while used.contains(c) { c += 1 }
            column[i] = c
            columns[cluster[i]] = max(columns[cluster[i]], c + 1)
        }

        return (0..<n).map { i in
            LaidOutItem(item: sorted[i], column: column[i], columnCount: columns[cluster[i]],
                        depth: depth[i], isContainer: isContainer[i])
        }
    }

    /// Horizontal inset, per nesting level, of an item drawn inside a container.
    static let nestInset: CGFloat = 9

    /// Where an item sits across a column `inner` points wide: its lane, pulled in by its
    /// nesting depth so the container's edges stay visible on both sides.
    static func horizontalFrame<Item: TimelineItem>(of item: LaidOutItem<Item>, inner: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let nest = CGFloat(item.depth) * nestInset
        let laneWidth = inner * item.widthFraction - (item.columnCount > 1 ? 2 : 0)
        let width = max(laneWidth - nest * 2, 14)
        let x = inner * item.xFraction + min(nest, max(0, (laneWidth - width) / 2))
        return (x, width)
    }
}
