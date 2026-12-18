import SwiftUI
import WebKit

/// A thin WKWebView wrapper of the PWA (brief: "a WKWebView of
/// https://family.tuppernet.co.uk ... so the main experience stays the PWA"), plus the
/// native plumbing a web page can't give itself: pull-to-refresh, safe areas, back/forward
/// swipe gestures, and — after a real "stuck on a blank brown screen, nothing renders" report
/// from Jon's own phone — full failure diagnostics and recovery (see WebDiagnostics.swift).
struct WebContainerView: UIViewRepresentable {
    let signInBridge: SignInBridge
    /// Bump to force a fresh load (the error screen's "Try again").
    let reloadTrigger: Int
    let onPageReady: () -> Void
    let onLoadFailure: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(signInBridge: signInBridge, onPageReady: onPageReady, onLoadFailure: onLoadFailure)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.userContentController.add(context.coordinator, name: "fwDiagnostics")
        configuration.userContentController.addUserScript(WebDiagnostics.forwardingScript)
        configuration.userContentController.addUserScript(WebDiagnostics.renderDetectionScript)

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic // honour safe areas, unlike a full-bleed kiosk app
        // Lets Safari's Web Inspector attach to this exact WKWebView (Develop menu, on a Mac on
        // the same network/cable) — how the real console/JS errors behind a stuck load actually
        // get read, alongside the os_log forwarding below. iOS 16.4+ only; harmless no-op before.
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }

        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(context.coordinator, action: #selector(Coordinator.handleRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl
        context.coordinator.webView = webView

        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)

        context.coordinator.startLoad()
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        guard context.coordinator.lastReloadTrigger != reloadTrigger else { return }
        context.coordinator.lastReloadTrigger = reloadTrigger
        context.coordinator.startLoad()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver, WKScriptMessageHandler {
        weak var webView: WKWebView?
        let signInBridge: SignInBridge
        let onPageReady: () -> Void
        let onLoadFailure: () -> Void
        var lastReloadTrigger = 0

        private var watchdog: DispatchWorkItem?
        /// Guards onPageReady/onLoadFailure so exactly one of them fires per `startLoad()` —
        /// whichever happens first among the "app-rendered" JS signal, didFail
        /// (ProvisionalNavigation), and the watchdog timing out for the second time.
        private var settled = false
        /// Confirmed live (first-cold-launch-after-install report, fixed by closing and
        /// reopening): didFinish can fire — and did, on a real device — while the JS app
        /// underneath never actually paints, consistent with the WebContent process's first-ever
        /// spin-up being slow. One silent reload is given the benefit of the doubt before the
        /// real error screen appears; this flag tracks whether that's already happened for the
        /// current `startLoad()`.
        private var hasReloadedOnce = false

        init(signInBridge: SignInBridge, onPageReady: @escaping () -> Void, onLoadFailure: @escaping () -> Void) {
            self.signInBridge = signInBridge
            self.onPageReady = onPageReady
            self.onLoadFailure = onLoadFailure
        }

        /// (Re)starts loading the production URL and arms the render watchdog. "Ready" is no
        /// longer didFinish (WebKit's own "the main frame finished loading", which can be true
        /// with nothing actually painted) — it's the "app-rendered" message from
        /// WebDiagnostics.renderDetectionScript, which polls for real DOM content.
        func startLoad() {
            settled = false
            hasReloadedOnce = false
            armWatchdog()
            webView?.load(URLRequest(url: AppConfig.baseURL))
        }

        /// ~8s: brief — "If it hasn't rendered within ~8s, reload the web view automatically
        /// once (silently), and only then show the error screen with Try again."
        private func armWatchdog() {
            watchdog?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.handleWatchdogTimeout()
            }
            watchdog = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: item)
        }

        private func handleWatchdogTimeout() {
            guard !settled else { return }
            if !hasReloadedOnce {
                hasReloadedOnce = true
                WebDiagnostics.log.error("app not rendered within 8s — reloading silently once")
                webView?.reload()
                armWatchdog() // the reload gets its own fresh 8s window before giving up for real
            } else {
                fail(reason: "app still not rendered after one silent reload")
            }
        }

        private func fail(reason: String) {
            guard !settled else { return }
            settled = true
            watchdog?.cancel()
            WebDiagnostics.log.error("\(reason, privacy: .public)")
            onLoadFailure()
        }

        private func markRendered() {
            guard !settled else { return }
            settled = true
            watchdog?.cancel()
            onPageReady()
        }

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            webView?.reload()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            WebDiagnostics.handle(message: message)
            if let body = message.body as? [String: Any], body["kind"] as? String == "app-rendered" {
                markRendered()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.refreshControl?.endRefreshing()
            // Deliberately does NOT call onPageReady — see startLoad()'s comment. WebKit finishing
            // the navigation is not the same thing as the page having painted anything.
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            webView.scrollView.refreshControl?.endRefreshing()
            fail(reason: "didFail: \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail(reason: "didFailProvisionalNavigation: \(error.localizedDescription)")
        }

        /// WebKit's content process (where the actual page runs) can be killed independently of
        /// the app itself — e.g. a memory-pressure jetsam — leaving the WKWebView alive but
        /// showing nothing, forever, with no further delegate callback unless this one reloads
        /// it. Brief: "reload on content-process termination".
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            WebDiagnostics.log.error("webContentProcessDidTerminate — reloading")
            startLoad()
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in signInBridge.cookieStoreDidChange(cookieStore) }
        }
    }
}
