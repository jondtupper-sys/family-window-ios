import Foundation

/// A tapped push notification's `itemId` needs to reach the live WKWebView
/// (WebContainerView.Coordinator owns it) from AppDelegate, which has no direct reference to it
/// — plain NotificationCenter is the simplest decoupling for a one-shot "navigate here" event.
enum OpenItemNotification {
    static let name = Notification.Name("uk.co.tuppernet.familywindow.openItem")

    static func post(itemId: String) {
        NotificationCenter.default.post(name: name, object: nil, userInfo: ["itemId": itemId])
    }
}
