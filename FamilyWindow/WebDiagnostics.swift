import Foundation
import OSLog
import WebKit

/// Everything needed to see what's actually happening inside the WKWebView from outside it —
/// built in response to a real stuck-brown-screen report (nothing rendered, no visible error).
/// `os_log` output is readable over SSH with no device interaction:
///   xcrun simctl spawn booted log stream --level debug --predicate 'subsystem == "uk.co.tuppernet.familywindow"'
enum WebDiagnostics {
    static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "webview")

    /// Forwards window.onerror, unhandledrejection and console.error/warn to a
    /// WKScriptMessageHandler named "fwDiagnostics" — the only way to see JS-side failures that
    /// never reach a WKNavigationDelegate callback at all (a script that throws during module
    /// evaluation, for instance, still "finishes" the navigation from WebKit's point of view).
    static let forwardingScript: WKUserScript = {
        let source = """
        (function () {
          function send(kind, detail) {
            try {
              window.webkit.messageHandlers.fwDiagnostics.postMessage({ kind: kind, detail: String(detail) });
            } catch (e) {}
          }
          window.addEventListener('error', function (e) {
            send('error', (e && e.message) ? (e.message + ' @ ' + e.filename + ':' + e.lineno) : e);
          });
          window.addEventListener('unhandledrejection', function (e) {
            send('unhandledrejection', e && e.reason ? e.reason : e);
          });
          var origError = console.error;
          console.error = function () {
            send('console.error', Array.prototype.slice.call(arguments).join(' '));
            origError.apply(console, arguments);
          };
          send('diagnostics-script-loaded', document.readyState);
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }()

    static func handle(message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        let kind = body["kind"] as? String ?? "unknown"
        let detail = body["detail"] as? String ?? ""
        log.error("JS \(kind, privacy: .public): \(detail, privacy: .public)")
    }
}
