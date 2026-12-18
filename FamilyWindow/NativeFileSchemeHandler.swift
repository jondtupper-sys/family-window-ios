import Foundation
import WebKit

/// Serves picked-photo bytes to the web page via a custom `fwnative://picked/<id>` scheme — the
/// web's existing share flow (people, preview, upload queue) stays completely unchanged; it just
/// fetches these URLs like any other resource and builds `File`/`Blob` objects from the result.
/// Brief's option (b), chosen over (a, a new staging-upload endpoint) because it needs no new
/// server-side work and keeps the web's own flow untouched.
///
/// **Needs a one-line server-side change (504, apps/api/src/middleware/security.ts):** the
/// page's CSP (`connectSrc: ["'self'"]`) blocks `fetch('fwnative://...')` from the page unless
/// extended to `["'self'", "fwnative:"]` — confirmed by reading that file directly, not assumed.
/// See this worker's report for the exact line.
@MainActor
final class NativeFileSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "fwnative"
    static let shared = NativeFileSchemeHandler()

    private var registry: [String: (fileURL: URL, mime: String)] = [:]

    func register(id: String, fileURL: URL, mime: String) {
        registry[id] = (fileURL, mime)
    }

    /// Called before starting a new pick — the previous batch's temp files and registry entries
    /// are done being useful once a new one begins.
    func clearAll() {
        for (_, entry) in registry {
            try? FileManager.default.removeItem(at: entry.fileURL)
        }
        registry.removeAll()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let id = url.pathComponents.last,
              let entry = registry[id],
              let data = try? Data(contentsOf: entry.fileURL)
        else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let response = URLResponse(url: url, mimeType: entry.mime, expectedContentLength: data.count, textEncodingName: nil)
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // The load in webView(_:start:) above is synchronous (reads the whole file at once) —
        // nothing in flight to cancel.
    }
}
