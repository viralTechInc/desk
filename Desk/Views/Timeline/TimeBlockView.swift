import SwiftUI

/// A colored time block: soft fill, strong left bar, legible ink.
struct TimeBlockView: View {
    let occurrence: EventOccurrence
    var isSelected = false
    var isDimmed = false
    var compact = false
    /// Under ~20 pt: one tiny line, no vertical padding, so a 15-minute sliver still reads.
    var micro = false
    /// Other blocks sit inside this one: draw it as a quiet band behind them (paler fill,
    /// a hairline in its colour) so the blocks on top stay legible.
    var isContainer = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let color = occurrence.category.color
        let ink = scheme == .dark ? Color.white.opacity(0.92) : occurrence.category.inkColor
        HStack(alignment: micro ? .center : .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color)
                .frame(width: 3)
                .padding(.vertical, micro ? 1 : 2)
            if micro {
                Text(occurrence.displayTitle)
                    .font(Font.system(size: 9.5, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(ink)
                    .padding(.horizontal, 5)
            } else {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(occurrence.displayTitle)
                        .font(compact ? Font.system(size: 11.5, weight: .medium) : Theme.eventLabel)
                        .lineLimit(compact ? 1 : 2)
                    if occurrence.isRecurring {
                        Image(systemName: occurrence.isException ? "arrow.trianglehead.2.clockwise.rotate.90" : "repeat")
                            .font(.system(size: 8.5, weight: .semibold))
                            .opacity(0.55)
                            .accessibilityHidden(true)
                    }
                    if compact {
                        Spacer(minLength: 0)
                        Text(TimeFormat.clock(occurrence.startMinutes, compact: true))
                            .font(Font.system(size: 10.5)).opacity(0.75).lineLimit(1)
                    }
                }
                if !compact {
                    Text(TimeFormat.range(occurrence.startMinutes, occurrence.endMinutes))
                        .font(Theme.eventTime)
                        .opacity(0.78)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 6)
            .padding(.vertical, compact ? 2 : 5)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: micro ? .leading : .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(color.opacity(isContainer ? (scheme == .dark ? 0.16 : 0.09) : (scheme == .dark ? 0.34 : 0.19)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(isSelected ? color : color.opacity(isContainer ? 0.35 : 0.0), lineWidth: isSelected ? 1.5 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .opacity(isDimmed ? 0.35 : 1)
        .animation(.easeOut(duration: 0.12), value: isSelected)
    }
}
