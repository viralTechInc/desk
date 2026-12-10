import SwiftUI

/// The whole app: one page (Day, Month, Projects or Assistant) under a floating tab bar, with the bottom of the
/// page fading out behind it.
struct RootScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack {
            DeskTheme.bgApp.ignoresSafeArea()

            switch model.tab {
            case .day: DayScreen()
            case .month: MonthScreen()
            case .projects: ProjectsScreen()
            case .assistant:
                AssistantView(model: model.assistant)
                    .safeAreaPadding(.bottom, 96)   // clear of the floating tab bar
            }
        }
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                LinearGradient(stops: [
                    .init(color: DeskTheme.bgApp.opacity(0), location: 0),
                    .init(color: DeskTheme.bgApp.opacity(0.92), location: 0.5),
                    .init(color: DeskTheme.bgApp, location: 1),
                ], startPoint: .top, endPoint: .bottom)
                    .frame(height: 150)
                    .allowsHitTesting(false)

                if model.tab == .day, model.dayMode == .schedule, !model.isReadOnly {
                    AddBlockButton { model.newBlock() }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, DeskTheme.margin)
                        .padding(.bottom, 110)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }

                FloatingTabBar(selection: $model.tab)
                    .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            // Down to the screen's edge, and through the keyboard: the bar stays where it is
            // (behind the keys) instead of riding on top of them, while the page above still
            // scrolls the line being typed into view.
            .ignoresSafeArea(edges: .bottom)
            .animation(.snappy(duration: 0.2), value: model.dayMode)
        }
        .overlay(alignment: .top) {
            // Pages scroll up behind the status bar; keep the clock and battery readable.
            VStack(spacing: 0) {
                Color.clear
                    .frame(height: 0)
                    .background { DeskTheme.bgApp.ignoresSafeArea(edges: .top) }
                LinearGradient(colors: [DeskTheme.bgApp, DeskTheme.bgApp.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 6)
            }
            .allowsHitTesting(false)
        }
        .sheet(item: $model.blockEdit) { edit in
            BlockEditorSheet(edit: edit)
        }
        .sheet(isPresented: $model.showsSharing) {
            PartnerSheet()
        }
        .sheet(isPresented: $model.showsCalendars) {
            CalendarsSheet()
        }
        .sheet(item: $model.shownEvent) { event in
            EventSheet(event: event)
        }
        .tint(DeskTheme.accentBlue)
    }
}

/// The coral + over the schedule.
private struct AddBlockButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image("icon/plus")
                .foregroundStyle(DeskTheme.bgApp)
                .frame(width: 56, height: 56)
                .background(DeskTheme.accentNow, in: Circle())
                .shadow(color: DeskTheme.shadow, radius: 8, y: 6)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Add a block")
    }
}
