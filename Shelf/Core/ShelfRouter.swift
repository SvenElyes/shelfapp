import SwiftUI
import UserNotifications

/// The shell's navigation, so a module can bring itself on screen (e.g. from its link or notification).
@MainActor @Observable
final class ShelfRouter {
    static let shared = ShelfRouter()

    var path = NavigationPath()

    /// Shows the module with this id, on top of the home grid.
    func show(_ moduleID: String) {
        var path = NavigationPath()
        path.append(ModuleRoute(id: moduleID))
        self.path = path
    }

    /// Hands a `shelf://<module>/…` link to the module that handles it.
    static func open(_ url: URL) {
        for module in ModuleRegistry.all where module.handle(url) { break }
    }
}

struct ModuleRoute: Hashable {
    let id: String
}

/// Opens a notification's `url` (from its userInfo) like a `shelf://` link, and shows banners while the app is open.
final class NotificationLinks: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationLinks()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let link = response.notification.request.content.userInfo["url"] as? String, let url = URL(string: link) else { return }
        await MainActor.run { ShelfRouter.open(url) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
