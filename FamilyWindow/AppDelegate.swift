import UIKit
import UserNotifications

/// SwiftUI apps still need a UIApplicationDelegate for APNs registration callbacks and
/// UNUserNotificationCenterDelegate — there's no SwiftUI-native equivalent for either. Wired in
/// via `@UIApplicationDelegateAdaptor` in FamilyWindowApp.swift.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        NativePushNotifications.refreshRegistrationAtLaunch()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in NativePushNotifications.didRegister(deviceToken: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in NativePushNotifications.didFailToRegister(error: error) }
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Shows the banner/sound/badge even while the app is already open — otherwise a
    /// foreground notification is silently swallowed by default.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }

    /// Brief: "On a notification tap, open the item: the payload carries itemId, and you
    /// navigate the web view to the viewer route."
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let itemId = response.notification.request.content.userInfo["itemId"] as? String {
            Task { @MainActor in OpenItemNotification.post(itemId: itemId) }
        }
        completionHandler()
    }
}
