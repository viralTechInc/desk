import SwiftUI

/// Desk on iPhone: the Figma file's variables under the same names (see Assets.xcassets).
/// The Figma file is the dark appearance; the light values follow the Mac app's light theme.
/// The app follows the phone's Light / Dark setting.
enum DeskTheme {
    // MARK: Colours
    static let bgApp = Color("bg/app")
    static let bgSurface = Color("bg/surface")
    static let bgElevated = Color("bg/elevated")
    static let bgSelected = Color("bg/selected")
    static let textPrimary = Color("text/primary")
    static let textSecondary = Color("text/secondary")
    static let textTertiary = Color("text/tertiary")
    static let borderSubtle = Color("border/subtle")
    static let borderStrong = Color("border/strong")
    static let accentBlue = Color("accent/blue")
    static let accentNow = Color("accent/now")
    static let accentSage = Color("accent/sage")
    static let accentSand = Color("accent/sand")
    /// Not in the Figma file: added so the Mac's six block categories stay distinct here.
    static let accentTeal = Color("accent/teal")
    static let accentMauve = Color("accent/mauve")
    /// Initials on a filled avatar.
    static let onAccent = Color("text/onAccent")
    /// Today's number on its coral disc.
    static let onNow = Color("text/onNow")
    /// Hour lines on the schedule.
    static let grid = Color("border/grid")
    /// The Plan | Schedule switch: its trough and the raised selected segment.
    static let controlTrack = Color("control/track")
    static let controlThumb = Color("control/thumb")
    /// Chips that sit on a surface (weekdays and categories in the block editor).
    static let controlFill = Color("control/fill")
    /// Strokes of the hatching over time that has passed.
    static let hatch = Color("hatch")
    static let shadow = Color("shadow")

    // MARK: Spacing
    /// Left and right page margin.
    static let margin: CGFloat = 24
    /// Gap between a page's sections.
    static let sectionGap: CGFloat = 22
    /// Room left under scrolling content so the last rows clear the floating tab bar.
    static let tabBarClearance: CGFloat = 140
}

/// Type. The Figma file sets its serif in Newsreader; this uses the system serif (New York),
/// as the Mac app does, so nothing has to be bundled. Swap the `.serif` lines here to change it.
enum DeskFont {
    static let wordmark = Font.system(.title2, design: .serif).weight(.medium).italic()
    static let title = Font.system(size: 38, weight: .medium, design: .serif)
    static let titleMuted = Font.system(size: 38, weight: .regular, design: .serif)
    /// Priority numbers and the month grid's day numbers.
    static let serifBody = Font.system(.body, design: .serif)
    static let serifNote = Font.system(.subheadline, design: .serif)
    static let previewTitle = Font.system(size: 19, weight: .medium, design: .serif)

    static let priority = Font.body
    static let task = Font.callout
    static let note = Font.subheadline
    static let subtitle = Font.system(size: 14)
    static let link = Font.system(size: 14, weight: .medium)
    static let sectionLabel = Font.caption.weight(.semibold)
    static let sectionTrailing = Font.footnote.weight(.medium)
    static let segment = Font.footnote
    static let chip = Font.caption.weight(.semibold)
    static let blockTitle = Font.system(size: 14, weight: .semibold)
    static let blockTime = Font.caption
    static let hourLabel = Font.caption2.weight(.medium)
    static let nowLabel = Font.caption2.weight(.bold)
    static let avatar = Font.caption2.weight(.bold)
    static let weekday = Font.caption2.weight(.semibold)
    static let tab = Font.system(size: 14)
}

extension BlockCategory {
    /// The category's colour on iPhone. Hues follow the Mac app (work blue, personal green,
    /// admin sand, fitness red, …) in the muted palette of the phone design.
    var tone: Color {
        switch self {
        case .work: DeskTheme.accentBlue
        case .personal: DeskTheme.accentSage
        case .admin: DeskTheme.accentSand
        case .fitness: DeskTheme.accentNow
        case .ownProjects: DeskTheme.accentTeal
        case .relationships: DeskTheme.accentMauve
        }
    }
}

/// Uppercase, letter-spaced section label with an optional trailing note
/// (TOP PRIORITIES · 2 of 3, UP NEXT · in 25 min).
struct SectionHeader: View {
    let title: String
    var trailing: String? = nil
    var trailingColor: Color = DeskTheme.textSecondary

    var body: some View {
        HStack {
            Text(title.uppercased())
                .font(DeskFont.sectionLabel)
                .tracking(1.2)
                .foregroundStyle(DeskTheme.textSecondary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing)
                    .font(DeskFont.sectionTrailing)
                    .foregroundStyle(trailingColor)
            }
        }
    }
}

/// One-pixel rule in the subtle border colour.
struct Rule: View {
    var color: Color = DeskTheme.borderSubtle
    var body: some View {
        Rectangle().fill(color).frame(height: 1)
    }
}

/// Small rounded label ("Today"). As a button it jumps somewhere; as a badge it only states.
struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(DeskFont.chip)
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.16), in: Capsule())
    }
}

/// A surface card: the Up Next block on a day, the day preview under the month.
struct SurfaceCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(DeskTheme.bgSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(DeskTheme.borderSubtle, lineWidth: 1))
    }
}

extension View {
    func surfaceCard() -> some View { modifier(SurfaceCard()) }
}

/// Dims a pressed control a little; used by the custom buttons so they still feel like buttons.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A `Form` dressed for Desk: the app background behind it and surface-coloured rows.
struct DeskForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            Group { content }
                .listRowBackground(DeskTheme.bgSurface)
        }
        .scrollContentBackground(.hidden)
        .background(DeskTheme.bgApp)
    }
}
