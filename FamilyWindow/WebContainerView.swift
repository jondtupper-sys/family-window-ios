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
        /// whichever happens first among didFinish, didFail(ProvisionalNavigation), and the
        /// watchdog timing out.
        private var settled = false

        init(signInBridge: SignInBridge, onPageReady: @escaping () -> Void, onLoadFailure: @escaping () -> Void) {
            self.signInBridge = signInBridge
            self.onPageReady = onPageReady
            self.onLoadFailure = onLoadFailure
        }

        /// (Re)starts loading the production URL and arms a ~10s watchdog — brief: "If the first
        /// load fails or the page hasn't rendered within ~10s, show a friendly native error
        /// screen ... instead of a blank colour." `didFinish` is WebKit's own "the main frame
        /// finished loading" signal, the closest thing to "rendered" available without deeper
        /// cooperation from the page itself.
        func startLoad() {
            settled = false
            watchdog?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.fail(reason: "watchdog: page not ready within 10s")
            }
            watchdog = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: item)
            webView?.load(URLRequest(url: AppConfig.baseURL))
        }

        private func fail(reason: String) {
            guard !settled else { return }
            settled = true
            watchdog?.cancel()
            WebDiagnostics.log.error("\(reason, privacy: .public)")
            onLoadFailure()
        }

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            webView?.reload()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            WebDiagnostics.handle(message: message)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.refreshControl?.endRefreshing()
            guard !settled else { return }
            settled = true
            watchdog?.cancel()
            onPageReady()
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
