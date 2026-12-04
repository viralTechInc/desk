import SwiftUI

/// Desk for iPhone. The planner's rules and storage are the Mac app's own source files
/// (`Desk/Domain`, `Desk/Persistence`, most of `Desk/Calendar`), compiled into this target
/// unchanged; only the views are the phone's.
@main
struct DeskiOSApp: App {
    @State private var model = AppModel.launch()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootScreen()
                .environment(model)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                model.becameActive()
            default:
                // Notebook text is saved on a short delay; write it out before the app can be suspended.
                model.store.flush()
            }
        }
    }
}
