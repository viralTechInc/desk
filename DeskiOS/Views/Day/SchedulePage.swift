import SwiftUI
import UIKit

/// The timeline half of a day: hour lines, the day's blocks, hatching over the hours already
/// gone and the now line. Touch and hold the grid, then drag, to block out time.
struct SchedulePage: View {
    @Environment(AppModel.self) private var model
    let date: LocalDate

    /// Minutes spanned by the block being dragged out, while a press is under way.
    @State private var ghost: ClosedRange<Int>?
    @State private var pressAnchor = 0

    /// Width of the hour labels plus the gap before the grid.
    private static let gutter: CGFloat = 52
    /// The first hour line sits level with the middle of its label.
    private static let topInset: CGFloat = 7
    private static let hourLabelWidth: CGFloat = 42
    private static let focusID = "schedule-focus"

    var body: some View {
        let entries = model.entries(on: date)
        let geometry = TimelineGeometry(startHour: 6, endHour: 22, hourHeight: 64).expanded(toInclude: entries)
        let today = model.today
        let nowMinutes = date == today ? model.nowMinutes : nil
        // How much of the day is behind us: all of an earlier day, none of a later one.
        let elapsed = date < today ? geometry.endMinutes : (nowMinutes.map { min(max($0, geometry.startMinutes), geometry.endMinutes) } ?? geometry.startMinutes)
        let focusY = focusOffset(geometry: geometry, entries: entries, now: nowMinutes)

        if !model.isReadOnly {
            CalendarBar(date: date)
                .padding(.horizontal, DeskTheme.margin)
                .padding(.bottom, 12)
        }
        ScrollViewReader { proxy in
            ScrollView {
                GeometryReader { space in
                    timeline(width: space.size.width, geometry: geometry, entries: entries,
                             nowMinutes: nowMinutes, elapsed: elapsed)
                }
                .frame(height: geometry.totalHeight + Self.topInset * 2)
                .background(alignment: .top) {
                    // An invisible marker at the height the page should open on.
                    VStack(spacing: 0) {
                        Color.clear.frame(height: max(focusY, 0))
                        Color.clear.frame(height: 1).id(Self.focusID)
                    }
                }
                .padding(.horizontal, DeskTheme.margin)
                .padding(.bottom, DeskTheme.tabBarClearance)
            }
            .scrollIndicators(.hidden)
            .onAppear { focus(proxy, onNow: nowMinutes != nil) }
            .onChange(of: date) { focus(proxy, onNow: date == model.today) }
            .onChange(of: model.owner) { focus(proxy, onNow: nowMinutes != nil) }
        }
    }

    // MARK: Opening position

    /// Today opens with the now line about two thirds down; other days at their first block
    /// or event (or 8:00 when there is none).
    private func focusOffset(geometry: TimelineGeometry, entries: [ScheduleEntry], now: Int?) -> CGFloat {
        if let now { return Self.topInset + geometry.y(forMinutes: now) }
        let first = entries.map(\.startMinutes).min() ?? 8 * 60
        return Self.topInset + geometry.y(forMinutes: max(first - 30, geometry.startMinutes))
    }

    private func focus(_ proxy: ScrollViewProxy, onNow: Bool) {
        // After layout, so the marker is where this day puts it.
        DispatchQueue.main.async {
            proxy.scrollTo(Self.focusID, anchor: onNow ? UnitPoint(x: 0.5, y: 0.66) : .top)
        }
    }

    // MARK: Timeline

    private func timeline(width: CGFloat, geometry: TimelineGeometry, entries: [ScheduleEntry],
                          nowMinutes: Int?, elapsed: Int) -> some View {
        let gridWidth = max(width - Self.gutter, 0)
        let inner = max(gridWidth - 8, 0)
        let nowY = nowMinutes.map { Self.topInset + geometry.y(forMinutes: $0) }
        let showsNow = nowMinutes.map { $0 >= geometry.startMinutes && $0 <= geometry.endMinutes } ?? false
        let isPastDay = date < model.today

        return ZStack(alignment: .topLeading) {
            PastHatch()
                .frame(width: gridWidth, height: max(geometry.y(forMinutes: elapsed), 0))
                .offset(x: Self.gutter, y: Self.topInset)

            ForEach(geometry.hours, id: \.self) { hour in
                let y = geometry.y(forMinutes: hour * 60)
                // The now label takes the hour label's place when they would collide.
                let crowded = showsNow && abs((nowY ?? -100) - Self.topInset - y) < 11
                Text(TimeFormat.clock(hour * 60, compact: true))
                    .font(DeskFont.hourLabel)
                    .foregroundStyle(DeskTheme.textSecondary)
                    .frame(width: Self.hourLabelWidth, height: 14, alignment: .trailing)
                    .opacity(crowded ? 0 : 1)
                    .offset(y: y)
                Rectangle()
                    .fill(DeskTheme.grid)
                    .frame(width: gridWidth, height: 1)
                    .offset(x: Self.gutter, y: Self.topInset + y)
            }
            .accessibilityHidden(true)

            if !model.isReadOnly {
                GridPressCatcher { phase, y in
                    pressed(phase, y: y, geometry: geometry)
                }
                .frame(width: gridWidth, height: geometry.totalHeight)
                .offset(x: Self.gutter, y: Self.topInset)
                .accessibilityHidden(true)
            }

            ForEach(OverlapLayout.layout(entries)) { item in
                let entry = item.item
                let frame = OverlapLayout.horizontalFrame(of: item, inner: inner)
                let height = max(geometry.height(forDuration: entry.endMinutes - entry.startMinutes) - 4, 14)
                let isPast = isPastDay || (nowMinutes.map { entry.endMinutes <= $0 } ?? false)
                let room = labelRoom(for: item, among: entries, geometry: geometry)
                let isCompact = min(height, room ?? height) < 40
                Button {
                    switch entry {
                    case .block(let occurrence): model.edit(occurrence)
                    case .external(let event): model.shownEvent = event
                    }
                } label: {
                    switch entry {
                    case .block(let occurrence):
                        TimeBlockCard(title: occurrence.displayTitle,
                                      detail: DeskFormat.range(occurrence.startMinutes, occurrence.endMinutes),
                                      tone: occurrence.category.tone, isCompact: isCompact, labelRoom: room)
                    case .external(let event):
                        TimeBlockCard(title: event.displayTitle, detail: DeskFormat.eventDetail(event, isCompact: isCompact),
                                      tone: event.color, isCompact: isCompact, labelRoom: room,
                                      symbol: event.conference == nil ? "calendar" : "video.fill", isOutlined: true)
                    }
                }
                .buttonStyle(PressableStyle())
                .disabled(model.isReadOnly && !entry.isExternal)
                .frame(width: frame.width, height: height)
                .opacity(isPast ? 0.55 : 1)
                .offset(x: Self.gutter + 4 + frame.x, y: Self.topInset + geometry.y(forMinutes: entry.startMinutes) + 2)
                .zIndex(Double(item.depth) + 1)
                .accessibilityLabel("\(entry.isExternal ? "Calendar event, " : "")\(entry.title), \(TimeFormat.range(entry.startMinutes, entry.endMinutes))")
            }

            if let ghost {
                TimeBlockCard(title: "New block", detail: DeskFormat.range(ghost.lowerBound, ghost.upperBound),
                              tone: DeskTheme.accentBlue, isCompact: geometry.height(forDuration: ghost.upperBound - ghost.lowerBound) < 44)
                    .frame(width: inner, height: max(geometry.height(forDuration: ghost.upperBound - ghost.lowerBound) - 4, 14))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DeskTheme.accentBlue, lineWidth: 1))
                    .offset(x: Self.gutter + 4, y: Self.topInset + geometry.y(forMinutes: ghost.lowerBound) + 2)
                    .zIndex(50)
                    .allowsHitTesting(false)
            }

            if showsNow, let nowY, let nowMinutes {
                NowMarker(label: DeskFormat.bareClock(nowMinutes), gutter: Self.gutter, gridWidth: gridWidth)
                    .offset(y: nowY - NowMarker.height / 2)
                    .zIndex(60)
                    .allowsHitTesting(false)
                    .accessibilityLabel("Now, \(TimeFormat.clock(nowMinutes))")
            }
        }
        .frame(width: width, height: geometry.totalHeight + Self.topInset * 2, alignment: .topLeading)
    }

    /// For a block that has shorter blocks sitting on top of it (a call inside "Work"): the
    /// height left for its own title above the first of them. Nil for every other block.
    private func labelRoom(for item: LaidOutItem<ScheduleEntry>, among entries: [ScheduleEntry],
                           geometry: TimelineGeometry) -> CGFloat? {
        guard item.isContainer else { return nil }
        let firstInside = entries.filter { OverlapLayout.contains(item.item, $0) }.map(\.startMinutes).min()
        guard let firstInside else { return nil }
        return max(geometry.height(forDuration: firstInside - item.item.startMinutes) - 2, 0)
    }

    // MARK: Press and drag to create

    private func pressed(_ phase: GridPressCatcher.Phase, y: CGFloat, geometry: TimelineGeometry) {
        let minute = geometry.snappedMinutes(forY: y)
        switch phase {
        case .began:
            pressAnchor = min(minute, geometry.endMinutes - 30)
            ghost = pressAnchor...(pressAnchor + 30)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            let lower = min(pressAnchor, minute)
            let upper = max(max(pressAnchor, minute), lower + 30)
            let next = lower...min(upper, TimeRules.dayMinutes)
            if next != ghost {
                ghost = next
                UISelectionFeedbackGenerator().selectionChanged()
            }
        case .ended:
            guard let range = ghost else { return }
            ghost = nil
            // A hold without a drag gives the usual hour.
            let end = range.upperBound - range.lowerBound <= 30 ? range.lowerBound + 60 : range.upperBound
            model.newBlock(start: range.lowerBound, end: min(end, TimeRules.dayMinutes))
        case .cancelled:
            ghost = nil
        }
    }
}

/// The now line: the time on the left, a dot on the grid's edge, a coral rule across it.
private struct NowMarker: View {
    static let height: CGFloat = 16
    let label: String
    let gutter: CGFloat
    let gridWidth: CGFloat

    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(DeskTheme.accentNow)
                .frame(width: gridWidth, height: 2)
                .offset(x: gutter)
            Circle()
                .fill(DeskTheme.accentNow)
                .frame(width: 10, height: 10)
                .offset(x: gutter - 5)
            Text(label)
                .font(DeskFont.nowLabel)
                .foregroundStyle(DeskTheme.accentNow)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(DeskTheme.bgApp)
                .frame(width: gutter - 8, alignment: .trailing)
        }
        .frame(height: Self.height)
    }
}

/// Diagonal hatching over time that has passed, as in the design: 45° lines seven points apart.
private struct PastHatch: View {
    var body: some View {
        Canvas { context, size in
            guard size.height > 0.5 else { return }
            var lines = Path()
            var x = -size.height
            while x < size.width {
                lines.move(to: CGPoint(x: x, y: size.height))
                lines.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 7
            }
            context.stroke(lines, with: .color(DeskTheme.hatch), lineWidth: 1)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Catches a touch-and-hold on the empty grid and reports where the finger is while it drags.
/// A UIKit long press, because it knows where the hold began and, once it has begun, keeps the
/// drag for itself, so a plain swipe still scrolls the day.
private struct GridPressCatcher: UIViewRepresentable {
    enum Phase { case began, changed, ended, cancelled }

    var onPress: (Phase, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPress: onPress) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handle(_:)))
        press.minimumPressDuration = 0.3
        view.addGestureRecognizer(press)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.onPress = onPress
    }

    @MainActor
    final class Coordinator: NSObject {
        var onPress: (Phase, CGFloat) -> Void
        private weak var scrollView: UIScrollView?

        init(onPress: @escaping (Phase, CGFloat) -> Void) {
            self.onPress = onPress
        }

        @objc func handle(_ recognizer: UILongPressGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let y = recognizer.location(in: view).y
            switch recognizer.state {
            case .began:
                // Hold the page still while a block is being dragged out.
                var ancestor = view.superview
                while let current = ancestor, !(current is UIScrollView) { ancestor = current.superview }
                scrollView = ancestor as? UIScrollView
                scrollView?.isScrollEnabled = false
                onPress(.began, y)
            case .changed:
                onPress(.changed, y)
            case .ended:
                scrollView?.isScrollEnabled = true
                onPress(.ended, y)
            case .cancelled, .failed:
                scrollView?.isScrollEnabled = true
                onPress(.cancelled, y)
            default:
                break
            }
        }
    }
}
