import AppKit
import UserNotifications

/// Desk's notifications: the evening's screen recap, and suggestions that can be answered on
/// the spot. There is one of these per app, because macOS has one delegate per app.
@MainActor
final class DeskNotifier: NSObject, UNUserNotificationCenterDelegate {
    private static let nudge = "suggestion"
    private static let yes = "suggestion.yes"
    private static let no = "suggestion.no"

    var openRecap: () -> Void = {}
    var openNudges: () -> Void = {}
    var answer: (UUID, Bool) -> Void = { _, _ in }

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.nudge,
            actions: [UNNotificationAction(identifier: Self.yes, title: "Yes"), UNNotificationAction(identifier: Self.no, title: "No")],
            intentIdentifiers: [])])
    }

    func askPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// The recap's says how long and how many, never what was on screen.
    func post(_ day: ScreenDay) {
        let content = UNMutableNotificationContent()
        content.title = "Your day on screen"
        content.body = Self.recapBody(day)
        post(content, id: "screen-recap-\(day.date.isoString)")
    }

    static func recapBody(_ day: ScreenDay) -> String {
        let ideas = day.recap?.ideas.count ?? 0
        let time = ScreenStats.time(ScreenStats(day.spans).total)
        return ideas == 0 ? "\(time) at the Mac. The recap is ready." : "\(time) at the Mac, and \(ideas) thing\(ideas == 1 ? "" : "s") that could be automated."
    }

    func post(_ nudge: Nudge, question: String) {
        // In front of Desk the question is already on the page.
        guard !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = question
        content.body = nudge.why
        content.categoryIdentifier = Self.nudge
        post(content, id: Self.id(nudge.id))
    }

    func withdraw(_ nudges: [UUID]) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: nudges.map(Self.id))
    }

    private func post(_ content: UNNotificationContent, id: String) {
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    private static func id(_ nudge: UUID) -> String { "\(Self.nudge)-\(nudge.uuidString)" }

    private func handle(_ id: String, _ action: String) {
        guard id.hasPrefix("\(Self.nudge)-") else { return openRecap() }
        switch (UUID(uuidString: String(id.dropFirst(Self.nudge.count + 1))), action) {
        case (let nudge?, Self.yes): answer(nudge, true)
        case (let nudge?, Self.no): answer(nudge, false)
        default: openNudges()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier, action = response.actionIdentifier
        await MainActor.run { handle(id, action) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
