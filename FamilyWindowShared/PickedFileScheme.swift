import Foundation

/// The one place the `fwnative://picked/<id>` URL shape is built *and* parsed — used by
/// `WebContainerView.Coordinator.runPhotoPicker` (builds the URL it hands to the page) and
/// `NativeFileSchemeHandler.webView(_:start:)` (parses it back out of the real `WKURLSchemeTask`
/// request). One implementation for both directions, so they can't silently drift apart — the
/// kind of URL-format assumption that's easy to get subtly wrong (a trailing slash, an encoded
/// vs. unencoded id) and otherwise only ever gets noticed on a real device.
enum PickedFileScheme {
    static func url(scheme: String, id: String) -> URL? {
        URL(string: "\(scheme)://picked/\(id)")
    }

    /// Only `<scheme>://picked/<id>` — anything else (another host, no id) is nil, never a
    /// lookup with a garbage key.
    static func id(from url: URL) -> String? {
        guard url.host == "picked" else { return nil }
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count == 1, let id = components.first, !id.isEmpty else { return nil }
        return id
    }
}
