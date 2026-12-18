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
          // Boot milestones for the launch diagnostics upload: how far a stuck first launch got.
          document.addEventListener('DOMContentLoaded', function () { send('phase', 'dom-content-loaded'); });
          window.addEventListener('load', function () { send('phase', 'window-load'); });
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }()

    /// Everything the page reports also goes into LaunchPhaseLog, so it reaches the server in the
    /// launch diagnostics upload: `phase` (boot milestones posted by apps/web's
    /// markNativeBootPhase and the script above), `app-rendered`, and every JS error.
    @MainActor
    static func handle(message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        let kind = body["kind"] as? String ?? "unknown"
        let detail = body["detail"] as? String ?? ""
        switch kind {
        case "phase":
            LaunchPhaseLog.mark("js:\(detail)")
        case "app-rendered", "native-bridge-loaded":
            break // marked by the Coordinator / not interesting in the timeline
        case "diagnostics-script-loaded":
            LaunchPhaseLog.mark("js:document-start", "readyState=\(detail)")
        default:
            LaunchPhaseLog.mark("js-\(kind)", detail)
            log.error("JS \(kind, privacy: .public): \(detail, privacy: .public)")
        }
    }

    /// `didFinish` (WKNavigationDelegate) only means WebKit's own definition of "the main frame
    /// finished loading" — confirmed, from a real first-cold-launch-after-install report, that
    /// this can fire while the React app underneath has never actually painted anything (closing
    /// and reopening the app "fixed" it — a warm WebContent process on the second launch,
    /// consistent with the first-ever process spin-up being slow enough that didFinish arrives
    /// before React does). Polls for real DOM content under #root and reports exactly once, via
    /// the same "fwDiagnostics" handler as everything else here, with a distinct `kind` so
    /// WebContainerView's Coordinator can treat it as the real "ready" signal instead of
    /// didFinish.
    static let renderDetectionScript: WKUserScript = {
        let source = """
        (function () {
          var attempts = 0;
          var maxAttempts = 200; // ~50s of polling at 250ms — far past this app's own Swift-side watchdog
          var timer = setInterval(function () {
            attempts++;
            var root = document.querySelector('#root');
            // A real screen, not apps/web's own "Loading…" placeholder (App.tsx marks that with
            // data-fw-boot) — found by reading App.tsx: that placeholder is a child of #root, so
            // the old children-only check called the app "rendered" before /me had even answered,
            // and the splash lifted onto a blank brown page.
            if (root && root.children && root.children.length > 0 && !root.querySelector('[data-fw-boot]')) {
              clearInterval(timer);
              try {
                window.webkit.messageHandlers.fwDiagnostics.postMessage({ kind: 'app-rendered', detail: 'children=' + root.children.length });
              } catch (e) {}
            } else if (attempts >= maxAttempts) {
              clearInterval(timer);
            }
          }, 250);
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }()
}
