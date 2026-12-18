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
        LaunchPhaseLog.mark("webview-creation-started")
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.userContentController.add(context.coordinator, name: "fwDiagnostics")
        configuration.userContentController.addUserScript(WebDiagnostics.forwardingScript)
        configuration.userContentController.addUserScript(WebDiagnostics.renderDetectionScript)
        configuration.userContentController.add(context.coordinator, name: "fwNative")
        configuration.userContentController.addUserScript(NativePasskeyBridge.bridgeScript)

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        // Brief's own suspicion while chasing "sits on the brown background for ages": whatever
        // the WKWebView itself paints before the page's own CSS has loaded (its default
        // background is white, not the page's eventual dark first-paint colour) should never be
        // the thing a person actually sees — SplashOverlayView is meant to cover it entirely.
        // Matching the webview's own idle background to the same terracotta as the splash/launch
        // screen is a cheap, independent second layer of defence: even in a transient
        // UIKit/SwiftUI compositing frame where this view's layer briefly shows through the
        // overlay above it (the splash's ZStack ordering can't guarantee zero such frames on a
        // real device the way it does in the simulator), what shows is the same brand colour as
        // the splash, not a jarring, unrelated one.
        webView.backgroundColor = UIColor(named: "LaunchBackground")
        webView.scrollView.backgroundColor = UIColor(named: "LaunchBackground")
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

        LaunchPhaseLog.mark("webview-created")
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
            LaunchPhaseLog.mark("load-started")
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
                LaunchPhaseLog.mark("watchdog-timeout-silent-reload")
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
            LaunchPhaseLog.mark("app-rendered")
            onPageReady()
        }

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            webView?.reload()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "fwDiagnostics":
                WebDiagnostics.handle(message: message)
                if let body = message.body as? [String: Any], body["kind"] as? String == "app-rendered" {
                    markRendered()
                }
            case "fwNative":
                handleNativeMessage(message)
            default:
                break
            }
        }

        // MARK: - Native passkey sign-in (brief: "do the passkey sign-in NATIVELY in the
        // container app" — WKWebView's own navigator.credentials.get() needs a user gesture and
        // shows the generic chooser; this runs the real ceremony with ASAuthorizationController
        // instead, via NativePasskeyAuth.swift).

        private var passkeyTask: Task<Void, Never>?

        private func handleNativeMessage(_ message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            // Never run two ceremonies at once — ASAuthorizationController's delegate is
            // one-shot per controller, and a second concurrent attempt would just conflict.
            // Also the "never loop" guard: a flood of signedOut messages collapses to the one
            // already in flight, not a new attempt each time. registerPasskey shares this same
            // guard — registration and assertion both drive an ASAuthorizationController, and
            // running one of each at once would conflict exactly the same way.
            guard passkeyTask == nil else {
                WebDiagnostics.log.error("ignoring \(type, privacy: .public) — a passkey ceremony is already in flight")
                return
            }
            let auto = (body["auto"] as? Bool) ?? false
            switch type {
            case "signedOut" where auto:
                passkeyTask = Task { [weak self] in
                    await self?.runNativePasskey(auto: true)
                    self?.passkeyTask = nil
                }
            case "requestPasskeySignIn":
                passkeyTask = Task { [weak self] in
                    await self?.runNativePasskey(auto: false)
                    self?.passkeyTask = nil
                }
            case "registerPasskey":
                guard let csrfToken = body["csrfToken"] as? String, !csrfToken.isEmpty else {
                    WebDiagnostics.log.error("registerPasskey message had no csrfToken")
                    Task { [weak self] in await self?.reportNativeRegisterResult(ok: false, reason: "no csrfToken") }
                    return
                }
                passkeyTask = Task { [weak self] in
                    await self?.runNativePasskeyRegistration(csrfToken: csrfToken)
                    self?.passkeyTask = nil
                }
            default:
                break
            }
        }

        private func runNativePasskey(auto: Bool) async {
            guard let window = webView?.window else {
                WebDiagnostics.log.error("no window to anchor the passkey ceremony to")
                if !auto { await reportNativeResult(ok: false, reason: "no window") }
                return
            }
            let credentialIdHint = KeychainStore.loadRememberedPasskeyCredentialId()
            let auth = NativePasskeyAuth()
            let outcome = await auth.run(auto: auto, credentialIdHint: credentialIdHint, anchorWindow: window)
            switch outcome {
            case .signedIn(let cookieHeader):
                await applySessionCookie(cookieHeader)
            case .notAttempted(let reason), .failed(let reason):
                // On cancel or failure: tell the page, so it shows the normal sign-in form —
                // brief's own wording, same handling for both outcomes from the page's point of
                // view (only the os_log detail differs, already logged inside NativePasskeyAuth).
                await reportNativeResult(ok: false, reason: reason)
            }
        }

        // MARK: - Native passkey registration (brief, after a real device report — see README's
        // "Face ID sign-in fails" section: web-side registration can land a passkey somewhere
        // native assertion can't see, so registration goes native too, via
        // NativePasskeyRegistration.swift).

        private func runNativePasskeyRegistration(csrfToken: String) async {
            guard let webView, let window = webView.window else {
                WebDiagnostics.log.error("no window to anchor the passkey registration ceremony to")
                await reportNativeRegisterResult(ok: false, reason: "no window")
                return
            }
            guard let cookieHeader = await currentSessionCookieHeader(webView: webView) else {
                WebDiagnostics.log.error("registerPasskey — no fw_session cookie in the webview's cookie store")
                await reportNativeRegisterResult(ok: false, reason: "not signed in")
                return
            }
            let registration = NativePasskeyRegistration()
            let outcome = await registration.run(
                cookieHeader: cookieHeader, csrfToken: csrfToken, deviceName: UIDevice.current.name, anchorWindow: window
            )
            switch outcome {
            case .registered:
                await reportNativeRegisterResult(ok: true, reason: nil)
            case .failed(let reason):
                await reportNativeRegisterResult(ok: false, reason: reason)
            }
        }

        private func currentSessionCookieHeader(webView: WKWebView) async -> String? {
            let cookies = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
            }
            guard let sessionCookie = cookies.first(where: { $0.name == "fw_session" }) else { return nil }
            return "\(sessionCookie.name)=\(sessionCookie.value)"
        }

        private func reportNativeRegisterResult(ok: Bool, reason: String?) async {
            var payload: [String: Any] = ["ok": ok]
            if let reason { payload["reason"] = reason }
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let json = String(data: data, encoding: .utf8)
            else { return }
            // A separate callback from FamilyWindowNativeResult (NativePasskeyBridge.swift's own
            // doc comment explains why: that one is wired to SignIn.tsx's sign-in state machine,
            // not Profile -> Security's registration button).
            let js = "window.FamilyWindowNativeRegisterResult && window.FamilyWindowNativeRegisterResult(\(json));"
            _ = try? await webView?.evaluateJavaScript(js)
        }

        /// Brief: "Take the Set-Cookie session cookie... and put it into the WKWebView's
        /// websiteDataStore.httpCookieStore, then reload the web view. The user lands signed
        /// in." Setting it into this same shared cookie store is also what makes
        /// `cookiesDidChange` fire below, same as an ordinary form sign-in — SignInBridge mints
        /// the upload token exactly the same way either way, with no extra code needed here.
        private func applySessionCookie(_ cookieHeader: String) async {
            guard let webView,
                  let url = webView.url ?? URL(string: AppConfig.baseURL.absoluteString),
                  let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": cookieHeader], for: url).first
            else {
                WebDiagnostics.log.error("couldn't parse/apply the native session cookie")
                return
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) {
                    continuation.resume()
                }
            }
            webView.reload()
        }

        private func reportNativeResult(ok: Bool, reason: String?) async {
            var payload: [String: Any] = ["ok": ok]
            if let reason { payload["reason"] = reason }
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let json = String(data: data, encoding: .utf8)
            else { return }
            let js = "window.FamilyWindowNativeResult && window.FamilyWindowNativeResult(\(json));"
            _ = try? await webView?.evaluateJavaScript(js)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            LaunchPhaseLog.mark("provisional-navigation-started")
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            LaunchPhaseLog.mark("navigation-committed")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.refreshControl?.endRefreshing()
            LaunchPhaseLog.mark("navigation-finished")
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
