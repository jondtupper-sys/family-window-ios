import Foundation

/// A tapped push notification's `itemId` needs to reach the live WKWebView
/// (WebContainerView.Coordinator owns it) from AppDelegate, which has no direct reference to it
/// — plain NotificationCenter is the simplest decoupling for a one-shot "navigate here" event.
///
/// Also kept as `pendingItemId` until the web view consumes it: a tap that *cold-launches* the
/// app arrives (AppDelegate's didReceive) before WebContainerView's Coordinator even exists to
/// observe the notification, and before the page could act on it — the first version lost it.
@MainActor
enum OpenItemNotification {
    static let name = Notification.Name("uk.co.tuppernet.familywindow.openItem")
    private(set) static var pendingItemId: String?

    static func post(itemId: String) {
        pendingItemId = itemId
        NotificationCenter.default.post(name: name, object: nil, userInfo: ["itemId": itemId])
    }

    /// Returns and clears the pending id — exactly one consumer opens it.
    static func takePending() -> String? {
        defer { pendingItemId = nil }
        return pendingItemId
    }
}
