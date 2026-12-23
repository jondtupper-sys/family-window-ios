import Foundation

/// The rules for the picture in a "Kathryn shared a photo" notification (the server's
/// family-window apps/api push/shareNotify.ts sends `imageUrl` with `mutable-content: 1`; the
/// FamilyWindowNotifications service extension downloads it and attaches it). Pure, so
/// FamilyWindowShareTests can check it; the extension itself can't run headlessly.
///
/// The link is a short-lived signed thumbnail link on our own server — the only thing the
/// extension will ever fetch. Anything else (another host, plain http, another path) is ignored
/// and the notification just shows its text.
enum NotificationImagePolicy {
    static let productionHost = "family.tuppernet.co.uk"
    static let thumbPathPrefix = "/api/v1/push/thumb/"
    /// Apple's limit for an image attachment is 10 MB; a thumbnail is a few tens of KB.
    static let maxBytes: Int64 = 10 * 1024 * 1024

    /// `allowLocalDebugHosts`: Debug builds may also fetch from a local test server over http.
    static func allowedURL(_ raw: String?, allowLocalDebugHosts: Bool = false) -> URL? {
        guard let raw, let url = URL(string: raw), let host = url.host?.lowercased(), url.path.hasPrefix(thumbPathPrefix) else { return nil }
        if url.scheme == "https", host == productionHost { return url }
        if allowLocalDebugHosts, ["127.0.0.1", "localhost"].contains(host), url.scheme == "http" || url.scheme == "https" { return url }
        return nil
    }

    /// The file extension UNNotificationAttachment needs to recognise the image, or nil for a type
    /// it can't show as a picture (then: text only).
    static func fileExtension(mime: String?) -> String? {
        switch mime?.lowercased().split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        default: return nil
        }
    }

    /// -1 (unknown length) is fine; the attachment itself refuses anything too big.
    static func acceptableLength(_ expected: Int64) -> Bool {
        expected <= maxBytes
    }
}
