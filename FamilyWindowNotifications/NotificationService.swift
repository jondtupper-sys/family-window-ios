import Foundation
import UserNotifications

/// Puts the photo into a "Kathryn shared a photo" notification (Jon, 2026-12-23: "bonus points if it
/// shows the content in the notification"). iOS hands every push with `mutable-content: 1` to this
/// extension first; it downloads the payload's `imageUrl` — a short-lived, single-item signed
/// thumbnail link (family-window apps/api push/thumbLinks.ts), fetched with no cookies, because the
/// link itself is the permission — and attaches it, so the picture shows in the banner and when
/// the notification is expanded.
///
/// Never in the way: no link, a link that isn't ours (NotificationImagePolicy), a failed or slow
/// download, or a type iOS can't show all deliver the notification exactly as sent, text only.
/// iOS gives an extension about 30 seconds; the request times out at 15, and
/// serviceExtensionTimeWillExpire delivers whatever there is if it gets that far.
final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttempt: UNMutableNotificationContent?
    private var download: URLSessionDownloadTask?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        lock.lock()
        self.contentHandler = contentHandler
        bestAttempt = content
        lock.unlock()

        #if DEBUG
        let allowLocal = true
        #else
        let allowLocal = false
        #endif
        guard let url = NotificationImagePolicy.allowedURL(content.userInfo["imageUrl"] as? String, allowLocalDebugHosts: allowLocal) else {
            deliver()
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let task = URLSession(configuration: config).downloadTask(with: url) { [weak self] location, response, _ in
            guard let self else { return }
            if let location, let attachment = Self.attachment(from: location, response: response) {
                self.lock.lock()
                self.bestAttempt?.attachments = [attachment]
                self.lock.unlock()
            }
            self.deliver()
        }
        lock.lock()
        download = task
        lock.unlock()
        task.resume()
    }

    override func serviceExtensionTimeWillExpire() {
        lock.lock()
        let task = download
        lock.unlock()
        task?.cancel()
        deliver()
    }

    /// Moves the downloaded file to a name with the right extension (UNNotificationAttachment goes
    /// by it), and wraps it. Nil for anything that isn't a 200 with a picture type iOS can show.
    private static func attachment(from location: URL, response: URLResponse?) -> UNNotificationAttachment? {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              NotificationImagePolicy.acceptableLength(http.expectedContentLength),
              let ext = NotificationImagePolicy.fileExtension(mime: http.mimeType)
        else { return nil }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            return try UNNotificationAttachment(identifier: "picture", url: destination, options: nil)
        } catch {
            return nil
        }
    }

    /// Exactly once, from whichever finishes first: the download, or iOS's deadline.
    private func deliver() {
        lock.lock()
        let handler = contentHandler
        let content = bestAttempt
        contentHandler = nil
        lock.unlock()
        guard let handler, let content else { return }
        handler(content)
    }
}
