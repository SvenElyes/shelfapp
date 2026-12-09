import SwiftUI
import UserNotifications

@main
struct ShelfApp: App {
    init() {
        UNUserNotificationCenter.current().delegate = NotificationLinks.shared
    }

    var body: some Scene {
        WindowGroup {
            ShelfView()
                .onOpenURL(perform: ShelfRouter.open)
        }
    }
}
