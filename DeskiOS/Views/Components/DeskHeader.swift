import SwiftUI

/// The top of every page: wordmark, whose desk, previous / next, a two-line serif title and a
/// line beneath it that starts with a "Today" chip.
struct DeskHeader<Subtitle: View>: View {
    @Environment(AppModel.self) private var model

    let title: String
    let titleMuted: String
    let previousLabel: String
    let nextLabel: String
    let onPrevious: () -> Void
    let onNext: () -> Void
    @ViewBuilder var subtitle: Subtitle

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("desk.")
                    .font(DeskFont.wordmark)
                    .foregroundStyle(DeskTheme.textPrimary)
                    .accessibilityLabel("Desk")
                Spacer(minLength: 8)
                PersonSwitcher()
                CircleIconButton(icon: "icon/chevL", label: previousLabel, action: onPrevious)
                CircleIconButton(icon: "icon/chevR", label: nextLabel, action: onNext)
            }
            .frame(height: 38)

            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(DeskFont.title)
                    .foregroundStyle(DeskTheme.textPrimary)
                    .frame(height: 42)
                Text(titleMuted)
                    .font(DeskFont.titleMuted)
                    .foregroundStyle(DeskTheme.textSecondary)
                    .frame(height: 42)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.top, 10)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            HStack(spacing: 10) {
                subtitle
            }
            .frame(minHeight: 22)
        }
    }
}

/// The line of grey text after the chip.
struct SubtitleText: View {
    let text: String
    var body: some View {
        Text(text)
            .font(DeskFont.subtitle)
            .foregroundStyle(DeskTheme.textSecondary)
            .lineLimit(1)
    }
}

/// Me / partner. The filled avatar is the desk on screen: blue for mine, sage for theirs.
/// With no partner connected yet, the second slot is a + that opens the sharing sheet.
struct PersonSwitcher: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let partner = model.partners.partner
        HStack(spacing: 2) {
            avatar(model.partners.myInitials, isOn: model.owner == .me, color: DeskTheme.accentBlue,
                   label: "My desk") { model.show(.me) }
            if let partner {
                avatar(partner.initials, isOn: model.owner == .partner, color: DeskTheme.accentSage,
                       label: "\(partner.possessive) desk") { model.show(.partner) }
            } else {
                Button { model.showsSharing = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(DeskTheme.textSecondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Connect a partner’s desk")
            }
        }
        .padding(3)
        .background(DeskTheme.bgSurface, in: Capsule())
        .overlay(Capsule().strokeBorder(DeskTheme.borderSubtle, lineWidth: 1))
        .contextMenu {
            Button("Sharing…", systemImage: "person.2") { model.showsSharing = true }
            Button("Calendars…", systemImage: "calendar") { model.connectCalendars() }
        }
    }

    private func avatar(_ initials: String, isOn: Bool, color: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(initials)
                .font(DeskFont.avatar)
                .foregroundStyle(isOn ? DeskTheme.onAccent : DeskTheme.textSecondary)
                .frame(width: 30, height: 30)
                .background(isOn ? color : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Round 36-point button holding one of the design's icons (previous / next).
struct CircleIconButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(icon)
                .foregroundStyle(DeskTheme.textPrimary)
                .frame(width: 36, height: 36)
                .background(DeskTheme.bgSurface, in: Circle())
                .overlay(Circle().strokeBorder(DeskTheme.borderSubtle, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}

/// Plan | Schedule. Drawn to the design (square-ish surface, raised selected segment) rather
/// than the system segmented control, whose shape and colours differ.
struct ModeSwitch: View {
    @Binding var selection: DayMode
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(DayMode.allCases) { mode in
                let isOn = mode == selection
                Button {
                    withAnimation(.snappy(duration: 0.22)) { selection = mode }
                } label: {
                    Text(mode.label)
                        .font(DeskFont.segment.weight(isOn ? .semibold : .medium))
                        .foregroundStyle(isOn ? DeskTheme.textPrimary : DeskTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background {
                            if isOn {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(DeskTheme.controlThumb)
                                    .shadow(color: DeskTheme.shadow.opacity(0.78), radius: 1.5, y: 1)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(3)
        .background(DeskTheme.controlTrack, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(DeskTheme.borderSubtle, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }
}

/// The floating tab bar (Day | Month | Projects). A custom pill, as designed, instead of the
/// system tab bar. It lists every `AppTab` and grows by about 100 points a page.
struct FloatingTabBar: View {
    @Binding var selection: AppTab

    /// 100 points a page up to three; narrower beyond, so four still fit a 402-point screen.
    static var width: CGFloat {
        let count = CGFloat(AppTab.allCases.count)
        return count * (count > 3 ? 92 : 100) + 10
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                item(tab)
            }
        }
        .padding(5)
        .frame(width: Self.width, height: 60)
        .background(DeskTheme.bgElevated, in: Capsule())
        .overlay(Capsule().strokeBorder(DeskTheme.borderStrong, lineWidth: 1))
        .shadow(color: DeskTheme.shadow, radius: 6, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private func item(_ tab: AppTab) -> some View {
        let isOn = tab == selection
        return Button {
            selection = tab
        } label: {
            HStack(spacing: 6) {
                icon(tab.icon)
                    .foregroundStyle(isOn ? DeskTheme.accentBlue : DeskTheme.textSecondary)
                Text(tab.title)
                    .font(DeskFont.tab.weight(isOn ? .semibold : .medium))
                    .foregroundStyle(isOn ? DeskTheme.textPrimary : DeskTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isOn ? DeskTheme.bgSelected : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder
    private func icon(_ icon: TabIcon) -> some View {
        switch icon {
        case .asset(let name):
            Image(name)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 18, height: 18)
        }
    }
}

/// A time block as the design draws it: tinted fill, a bar of the category colour on the
/// left, title over time. Used in the timeline and in the Up Next card.
struct TimeBlockCard: View {
    let title: String
    let detail: String
    let tone: Color
    /// Short blocks (under about 40 points) put the time beside the title.
    var isCompact = false
    /// A block with shorter blocks drawn on top of it keeps its words in the strip above the
    /// first of them; nil when the whole block is free for them.
    var labelRoom: CGFloat? = nil
    /// Calendar events: a small symbol before the title and a dashed outline instead of a
    /// solid fill, because Desk can't change them.
    var symbol: String? = nil
    var isOutlined = false

    var body: some View {
        Group {
            if let labelRoom, labelRoom < 14 {
                Color.clear   // no room for words: the band alone
            } else if isCompact {
                HStack(spacing: 8) {
                    titleText
                    detailText
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                    detailText
                }
                .padding(.vertical, 8)
            }
        }
        .lineLimit(1)
        .padding(.leading, 15)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: labelRoom, alignment: isCompact ? .center : .top)
        .clipped()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isCompact && labelRoom == nil ? .leading : .topLeading)
        .background(isOutlined ? DeskTheme.bgApp : .clear)
        .background(tone.opacity(isOutlined ? 0.10 : 0.18))
        .overlay(alignment: .leading) {
            Rectangle().fill(tone).frame(width: 3)
        }
        .overlay {
            if isOutlined {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(tone.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var titleText: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(DeskTheme.textSecondary)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(DeskFont.blockTitle)
                .foregroundStyle(DeskTheme.textPrimary)
        }
    }

    private var detailText: some View {
        Text(detail)
            .font(DeskFont.blockTime)
            .foregroundStyle(DeskTheme.textSecondary)
    }
}
