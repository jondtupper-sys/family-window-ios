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

    /// Returns a plain host view rather than the WKWebView itself, so the Coordinator can swap in
    /// a brand-new WKWebView instance as the last automatic recovery step (brief: "a new WKWebView
    /// instance if needed ... Jon must never need to kill the app") without SwiftUI's involvement.
    func makeUIView(context: Context) -> WebViewHost {
        let host = WebViewHost()
        host.backgroundColor = WebViewHost.pageFirstPaint
        let coordinator = context.coordinator
        coordinator.host = host
        host.onFirstWindow = { [weak coordinator] in coordinator?.hostDidEnterWindow() }
        coordinator.installFreshWebView(reason: "initial")
        coordinator.startLoad()
        return host
    }

    func updateUIView(_ uiView: WebViewHost, context: Context) {
        guard context.coordinator.lastReloadTrigger != reloadTrigger else { return }
        context.coordinator.lastReloadTrigger = reloadTrigger
        // "Try again" on the error screen: always a brand-new web view, never the one that failed.
        context.coordinator.installFreshWebView(reason: "try-again")
        context.coordinator.startLoad()
    }

    static func dismantleUIView(_ uiView: WebViewHost, coordinator: Coordinator) {
        coordinator.tearDownWebView()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver, WKScriptMessageHandler {
        weak var webView: WKWebView?
        weak var host: WebViewHost?
        let signInBridge: SignInBridge
        let onPageReady: () -> Void
        let onLoadFailure: () -> Void
        var lastReloadTrigger = 0

        private var watchdog: DispatchWorkItem?
        /// Guards onPageReady/onLoadFailure so exactly one of them fires per `startLoad()` —
        /// whichever happens first among the "app-rendered" JS signal, a non-recoverable didFail,
        /// and the watchdog's last step.
        private var settled = false
        private var hasRenderedOnce = false
        /// How far automatic recovery has got for the current `startLoad()` (brief: "if there's no
        /// render signal by ~6s, do a hard reload (a new WKWebView instance if needed, or
        /// reloadFromOrigin). Jon must never need to kill the app"):
        ///   0 -> nothing yet; at ~6s with no render: reloadFromOrigin (or a fresh load if nothing
        ///        ever committed — reload() is a silent no-op then);
        ///   1 -> at ~12s: throw the WKWebView away and load in a brand-new instance — the
        ///        in-process equivalent of what killing and reopening the app does;
        ///   2 -> at ~20s: only now the "Couldn't reach Family Window" screen.
        private var recoveryStep = 0
        private var pendingLoadUntilWindow = false
        private var loadAttempt = 0

        static let firstWatchdogSeconds: TimeInterval = 6
        static let secondWatchdogSeconds: TimeInterval = 6
        static let finalWatchdogSeconds: TimeInterval = 8

        init(signInBridge: SignInBridge, onPageReady: @escaping () -> Void, onLoadFailure: @escaping () -> Void) {
            self.signInBridge = signInBridge
            self.onPageReady = onPageReady
            self.onLoadFailure = onLoadFailure
            super.init()
            // A tapped push notification (AppDelegate, which has no reference to this webView)
            // posts here; this is how the tap reaches the live page. Brief: "On a notification
            // tap, open the item... navigate the web view to the viewer route."
            NotificationCenter.default.addObserver(
                self, selector: #selector(handleOpenItemNotification(_:)), name: OpenItemNotification.name, object: nil
            )
            // "Straight to Face ID" (DeviceSignIn.swift): keep the page's view of the key id
            // current, and give the automatic sign-in one fresh chance on every return to the
            // foreground (brief: "only on cold launch or return to foreground").
            NotificationCenter.default.addObserver(
                self, selector: #selector(refreshDeviceSignInBridge), name: DeviceSignIn.keyIdChanged, object: nil
            )
            // Same for the push token, which Sign out names in /auth/logout.
            NotificationCenter.default.addObserver(
                self, selector: #selector(refreshDeviceSignInBridge), name: NativePushNotifications.tokenChanged, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(handleWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil
            )
            // The cookie jar as it was at launch: a session cookie already there is not a new
            // sign-in (so nothing to mint for), and lets a later disappearance be seen as a sign-out.
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                let value = cookies.first(where: { $0.name == "fw_session" })?.value
                Task { @MainActor in DeviceSignIn.shared.snapshotAtLaunch(sessionValue: value) }
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func handleOpenItemNotification(_ notification: Notification) {
            // Before the first render the page can't act on it yet — markRendered picks it up.
            guard hasRenderedOnce, let itemId = OpenItemNotification.takePending() else { return }
            Task { await openItem(itemId) }
        }

        /// Brief: "On a notification tap, open the item... navigate the web view to the viewer
        /// route." Preferred: `window.FamilyWindowNativeOpenItem({itemId})` (504's web side),
        /// which opens the viewer in place with no reload. A web build without it gets a full
        /// load of `/?item=<id>` instead.
        private func openItem(_ itemId: String) async {
            LaunchPhaseLog.mark("open-item-from-push")
            guard let webView,
                  let data = try? JSONSerialization.data(withJSONObject: ["itemId": itemId]),
                  let json = String(data: data, encoding: .utf8)
            else { return }
            let js = "typeof window.FamilyWindowNativeOpenItem === 'function' ? (window.FamilyWindowNativeOpenItem(\(json)), true) : false"
            let handled = (try? await webView.evaluateJavaScript(js)) as? Bool ?? false
            guard !handled else { return }
            var components = URLComponents(url: AppConfig.baseURL, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "item", value: itemId)]
            if let url = components?.url { webView.load(URLRequest(url: url)) }
        }

        // MARK: - Web view lifecycle

        /// Builds a brand-new WKWebView (own configuration and user content controller) and puts
        /// it in the host, replacing any previous one.
        func installFreshWebView(reason: String) {
            tearDownWebView()
            LaunchPhaseLog.mark("webview-creation-started", reason)
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .default()
            configuration.allowsInlineMediaPlayback = true
            let handler = WeakScriptMessageHandler(self)
            configuration.userContentController.add(handler, name: "fwDiagnostics")
            configuration.userContentController.add(handler, name: "fwNative")
            installUserScripts(on: configuration.userContentController)
            configuration.setURLSchemeHandler(NativeFileSchemeHandler.shared, forURLScheme: NativeFileSchemeHandler.scheme)

            let webView = WKWebView(frame: host?.bounds ?? .zero, configuration: configuration)
            webView.navigationDelegate = self
            // Only for requestMediaCapturePermissionFor (below) — "Record a voice message".
            webView.uiDelegate = self
            // The page's own first-paint colour (apps/web/index.html's inline style), not the
            // splash terracotta: Jon's screenshot showed a terracotta band across the bottom ~4%
            // of the sign-in page — this WKWebView's own background showing through the bottom
            // safe-area content inset (34pt of an 852pt screen = 4.0%). The splash covers loading
            // anyway; nothing here should ever be a colour the page itself doesn't use.
            webView.backgroundColor = WebViewHost.pageFirstPaint
            webView.scrollView.backgroundColor = WebViewHost.pageFirstPaint
            webView.allowsBackForwardNavigationGestures = true
            // .never, not .automatic: the page is a full-bleed PWA (viewport-fit=cover) that pads
            // itself with env(safe-area-inset-*) everywhere (apps/web/src/styles.css). .automatic
            // added a second, native bottom inset under it — the empty band in that screenshot.
            webView.scrollView.contentInsetAdjustmentBehavior = .never
            // Lets Safari's Web Inspector attach to this exact WKWebView (Develop menu).
            // Debug builds only: a TestFlight/App Store install must not let a connected Mac's
            // Safari attach to the family's signed-in page.
            #if DEBUG
            if #available(iOS 16.4, *) {
                webView.isInspectable = true
            }
            #endif

            let refreshControl = UIRefreshControl()
            refreshControl.addTarget(self, action: #selector(handleRefresh(_:)), for: .valueChanged)
            webView.scrollView.refreshControl = refreshControl

            configuration.websiteDataStore.httpCookieStore.add(self)
            host?.embed(webView)
            self.webView = webView
            LaunchPhaseLog.mark("webview-created", host?.window == nil ? "not-in-window-yet" : "in-window")
        }

        private func installUserScripts(on controller: WKUserContentController) {
            controller.addUserScript(WebDiagnostics.forwardingScript)
            controller.addUserScript(WebDiagnostics.renderDetectionScript)
            let (keyId, apnsToken) = MainActor.assumeIsolated { (DeviceSignIn.shared.keyId, NativePushNotifications.latestTokenHex) }
            controller.addUserScript(NativePasskeyBridge.bridgeScript(deviceSignInKeyId: keyId, apnsToken: apnsToken))
        }

        /// The device sign-in key was minted or deleted: swap the document-start bridge script (for
        /// the next load) and update the page already on screen in place, so a sign-out right now
        /// sends the right key id to /auth/logout.
        @objc private func refreshDeviceSignInBridge() {
            guard let webView else { return }
            let controller = webView.configuration.userContentController
            controller.removeAllUserScripts()
            installUserScripts(on: controller)
            let (keyId, apnsToken) = MainActor.assumeIsolated { (DeviceSignIn.shared.keyId, NativePushNotifications.latestTokenHex) }
            webView.evaluateJavaScript(NativePasskeyBridge.liveKeyIdUpdate(deviceSignInKeyId: keyId, apnsToken: apnsToken), completionHandler: nil)
        }

        func tearDownWebView() {
            guard let old = webView else { return }
            old.stopLoading()
            old.navigationDelegate = nil
            old.configuration.userContentController.removeAllScriptMessageHandlers()
            old.configuration.websiteDataStore.httpCookieStore.remove(self)
            old.removeFromSuperview()
            webView = nil
        }

        func hostDidEnterWindow() {
            LaunchPhaseLog.mark("host-in-window")
            guard pendingLoadUntilWindow else { return }
            pendingLoadUntilWindow = false
            performLoad(cachePolicy: .useProtocolCachePolicy)
        }

        /// (Re)starts loading the production URL and arms the render watchdog. "Ready" is not
        /// didFinish (WebKit's own "the main frame finished loading", which can be true with
        /// nothing actually painted) — it's the "app-rendered" message from
        /// WebDiagnostics.renderDetectionScript, which waits for a real screen.
        func startLoad() {
            settled = false
            recoveryStep = 0
            armWatchdog(after: Self.firstWatchdogSeconds)
            if host?.window == nil {
                // First launch: wait for the host to be in the window (didMoveToWindow), with a
                // short backstop so a missed callback can never mean "never loads".
                pendingLoadUntilWindow = true
                LaunchPhaseLog.mark("load-deferred-until-window")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self, self.pendingLoadUntilWindow else { return }
                    self.pendingLoadUntilWindow = false
                    LaunchPhaseLog.mark("load-started-without-window")
                    self.performLoad(cachePolicy: .useProtocolCachePolicy)
                }
                return
            }
            performLoad(cachePolicy: .useProtocolCachePolicy)
        }

        private func performLoad(cachePolicy: URLRequest.CachePolicy) {
            loadAttempt += 1
            LaunchPhaseLog.mark("load-started", "attempt=\(loadAttempt) step=\(recoveryStep)")
            webView?.load(URLRequest(url: AppConfig.baseURL, cachePolicy: cachePolicy, timeoutInterval: 15))
        }

        private func armWatchdog(after seconds: TimeInterval) {
            watchdog?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.advanceRecovery(trigger: "watchdog")
            }
            watchdog = item
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        }

        /// One step further along the recovery ladder (see `recoveryStep`). Called by the
        /// watchdog, and early by a recoverable navigation failure or a content-process crash.
        private func advanceRecovery(trigger: String) {
            guard !settled else { return }
            switch recoveryStep {
            case 0:
                recoveryStep = 1
                LaunchPhaseLog.mark("recovery-reload-from-origin", trigger)
                WebDiagnostics.log.error("app not rendered (\(trigger, privacy: .public)) — reloadFromOrigin")
                LaunchDiagnosticsUploader.send(reason: "recovery-reload")
                if let webView, webView.url != nil {
                    webView.reloadFromOrigin()
                } else {
                    // Nothing ever committed: reload()/reloadFromOrigin() would silently do nothing.
                    performLoad(cachePolicy: .reloadIgnoringLocalCacheData)
                }
                armWatchdog(after: Self.secondWatchdogSeconds)
            case 1:
                recoveryStep = 2
                LaunchPhaseLog.mark("recovery-fresh-webview", trigger)
                WebDiagnostics.log.error("app still not rendered (\(trigger, privacy: .public)) — brand-new WKWebView")
                LaunchDiagnosticsUploader.send(reason: "recovery-fresh-webview")
                installFreshWebView(reason: "recovery")
                performLoad(cachePolicy: .reloadIgnoringLocalCacheData)
                armWatchdog(after: Self.finalWatchdogSeconds)
            default:
                fail(reason: "app still not rendered after reloadFromOrigin and a fresh web view (\(trigger))")
            }
        }

        private func fail(reason: String) {
            guard !settled else { return }
            settled = true
            watchdog?.cancel()
            LaunchPhaseLog.mark("load-failed-error-screen", reason)
            WebDiagnostics.log.error("\(reason, privacy: .public)")
            LaunchDiagnosticsUploader.send(reason: "error-screen")
            onLoadFailure()
        }

        private func markRendered(detail: String) {
            guard !settled else { return }
            settled = true
            hasRenderedOnce = true
            watchdog?.cancel()
            LaunchPhaseLog.mark("app-rendered", detail)
            onPageReady()
            if let itemId = OpenItemNotification.takePending() {
                Task { await openItem(itemId) }
            }
        }

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            webView?.reload()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "fwDiagnostics":
                WebDiagnostics.handle(message: message)
                if let body = message.body as? [String: Any], body["kind"] as? String == "app-rendered" {
                    markRendered(detail: body["detail"] as? String ?? "")
                }
                // The page's own boot milestone (apps/web App.tsx refreshMe -> markNativeBootPhase).
                if let body = message.body as? [String: Any], body["kind"] as? String == "phase",
                   (body["detail"] as? String)?.hasPrefix("me-failed unauthorized") == true {
                    handlePageUnauthorized()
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
            switch type {
            case "enableNotifications":
                // No in-flight guard needed — this just opens the system permission sheet, which
                // iOS itself already de-dupes/no-ops on a repeat call.
                NativePushNotifications.requestPermissionExplicitly()
                return
            case "pickPhotos":
                handlePickPhotos(body)
                return
            case "signedOutByUser":
                // Posted by the page BEFORE it calls /auth/logout (apps/web App.tsx handleLogout).
                MainActor.assumeIsolated { DeviceSignIn.shared.userSignedOut() }
                return
            case "enableFaceIDSignIn":
                // Profile -> Security's "Turn on Face ID for this iPhone".
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let sessionValue = await self.currentSessionCookieValue()
                    let result = await DeviceSignIn.shared.enrolFromProfile(sessionValue: sessionValue)
                    var payload: [String: Any] = ["ok": result.ok]
                    if let code = result.code { payload["code"] = code }
                    guard let data = try? JSONSerialization.data(withJSONObject: payload),
                          let json = String(data: data, encoding: .utf8) else { return }
                    _ = try? await self.webView?.evaluateJavaScript(
                        "window.FamilyWindowNativeFaceIDResult && window.FamilyWindowNativeFaceIDResult(\(json));"
                    )
                }
                return
            case "deviceSignInKeyRemoved":
                if let keyId = body["keyId"] as? String {
                    MainActor.assumeIsolated { DeviceSignIn.shared.keyRemovedInProfile(keyId: keyId) }
                }
                return
            default:
                break
            }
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
                passkeyTask = Task { @MainActor [weak self] in
                    await self?.runPageRequestedAutoSignIn()
                    self?.passkeyTask = nil
                }
            case "requestPasskeySignIn":
                passkeyTask = Task { @MainActor [weak self] in
                    await self?.runManualSignIn()
                    self?.passkeyTask = nil
                }
            case "registerPasskey":
                guard let csrfToken = body["csrfToken"] as? String, !csrfToken.isEmpty else {
                    WebDiagnostics.log.error("registerPasskey message had no csrfToken")
                    Task { [weak self] in await self?.reportNativeRegisterResult(ok: false, code: "failed", reason: "no csrfToken") }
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

        // MARK: - Native photo picker (brief: "skips the iOS Photo Library / Take Photo / Choose
        // Files menu" — a PHPickerViewController instead, with files handed to the page over the
        // fwnative:// scheme handler rather than base64, to avoid bloating evaluateJavaScript
        // calls for large videos).

        private var pickerTask: Task<Void, Never>?

        private func handlePickPhotos(_ body: [String: Any]) {
            guard pickerTask == nil else {
                WebDiagnostics.log.error("ignoring pickPhotos — a picker is already in flight")
                return
            }
            let max = (body["max"] as? Int) ?? 10
            let append = (body["append"] as? Bool) ?? false
            pickerTask = Task { [weak self] in
                await self?.runPhotoPicker(max: max, append: append)
                self?.pickerTask = nil
            }
        }

        private func runPhotoPicker(max: Int, append: Bool) async {
            guard let presenter = webView?.window?.rootViewController else {
                WebDiagnostics.log.error("no view controller to present the photo picker from")
                await reportPickedPhotos(items: [], cancelled: true)
                return
            }
            // A fresh pick replaces whatever the scheme handler was still serving from a previous
            // one — unless the page asked to append to an in-progress selection, in which case
            // those files must stay registered and reachable.
            if !append {
                NativeFileSchemeHandler.shared.clearAll()
            }
            let picker = NativePhotoPicker()
            let outcome = await picker.present(max: max, from: presenter)
            switch outcome {
            case .cancelled:
                await reportPickedPhotos(items: [], cancelled: true)
            case .picked(let pickedItems, let failedCount):
                var payloadItems: [[String: Any]] = []
                for item in pickedItems {
                    guard let url = PickedFileScheme.url(scheme: NativeFileSchemeHandler.scheme, id: item.id) else { continue }
                    NativeFileSchemeHandler.shared.register(id: item.id, fileURL: item.fileURL, mime: item.mime)
                    var payload: [String: Any] = [
                        "url": url.absoluteString,
                        "name": item.name,
                        "mime": item.mime,
                        "size": item.size,
                        "isVideo": item.isVideo,
                    ]
                    // Matches the web's own EventDate shape (apps/web/src/screens/wizard/readPhotoExif.ts:
                    // `{ precision: 'day', year, month, day }`), day-precision only — never a full
                    // timestamp, since that's not what EXIF DateTimeOriginal actually guarantees.
                    if case let .day(year, month, day) = item.eventDate {
                        payload["takenAt"] = ["precision": "day", "year": year, "month": month, "day": day]
                    }
                    if let lat = item.lat { payload["lat"] = lat }
                    if let lon = item.lon { payload["lon"] = lon }
                    payloadItems.append(payload)
                }
                await reportPickedPhotos(items: payloadItems, cancelled: false, failedCount: failedCount)
            }
        }

        private func reportPickedPhotos(items: [[String: Any]], cancelled: Bool, failedCount: Int = 0) async {
            let payload: [String: Any] = ["type": "pickedPhotos", "items": items, "cancelled": cancelled, "failed": failedCount]
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let json = String(data: data, encoding: .utf8)
            else { return }
            let js = "window.FamilyWindowNativePicked && window.FamilyWindowNativePicked(\(json));"
            _ = try? await webView?.evaluateJavaScript(js)
        }

        private func runNativePasskey(auto: Bool) async {
            guard let window = webView?.window else {
                WebDiagnostics.log.error("no window to anchor the passkey ceremony to")
                await reportNativeResult(ok: false, auto: auto, code: "failed", reason: "no window")
                return
            }
            let auth = NativePasskeyAuth()
            let outcome = await auth.run(auto: auto, anchorWindow: window)
            switch outcome {
            case .signedIn(let cookie):
                await applySessionCookie(cookie)
            case .failed(let code, let reason):
                // The page decides what (if anything) to show from `code` + `auto` — never the raw
                // reason; the automatic attempt shows nothing at all (brief).
                await reportNativeResult(ok: false, auto: auto, code: code, reason: reason)
            }
        }

        // MARK: - Automatic sign-in: device key (Face ID only) first, then the passkey
        // (DeviceSignIn.swift / AutoSignInGate explain when each may run).

        /// The page's `{type:'signedOut', auto:true}`, posted every time the sign-in screen mounts.
        /// Only acted on once per cold launch / foreground, and never straight after a sign-out
        /// (brief: at 14:50:06 a passkey attempt fired 70ms after /auth/logout). A skipped attempt
        /// still answers the page, so its "Signing in with Face ID…" state ends at once.
        @MainActor
        private func runPageRequestedAutoSignIn() async {
            let sessionValue = await currentSessionCookieValue()
            guard DeviceSignIn.shared.takePageRequestedAttempt(sessionCookiePresent: sessionValue != nil) else {
                LaunchPhaseLog.mark("auto-signin-skipped", "not a cold launch/foreground, or just signed out")
                await reportNativeResult(ok: false, auto: true, code: "no_credential", reason: "auto attempt skipped")
                return
            }
            await runAutomaticSignIn()
        }

        /// Back from the background while signed out: same automatic attempt as a cold launch. The
        /// page doesn't remount on a foreground, so native checks `/me` itself first. Not on the
        /// cold launch's own foreground notification (nothing has rendered yet — the page's own
        /// message covers that), and never while a ceremony or the photo picker is up.
        @objc private func handleWillEnterForeground() {
            MainActor.assumeIsolated { DeviceSignIn.shared.enteredForeground() }
            guard hasRenderedOnce, passkeyTask == nil, pickerTask == nil else { return }
            passkeyTask = Task { @MainActor [weak self] in
                guard let self else { return }
                // Spent before the /me check (AutoSignInGate.takeForegroundAttempt says why).
                if DeviceSignIn.shared.takeForegroundAttempt() {
                    let sessionValue = await self.currentSessionCookieValue()
                    if await DeviceSignIn.isSignedOut(sessionValue: sessionValue) {
                        LaunchPhaseLog.mark("auto-signin-foreground")
                        await self.runAutomaticSignIn()
                    }
                }
                self.passkeyTask = nil
            }
        }

        /// Brief: key present -> Face ID only, then /auth/device-signin, then the same cookie +
        /// reload as the passkey path. No key -> the existing automatic passkey attempt. Cancel ->
        /// stay on the sign-in page with nothing on top. `device_key_invalid`, Face ID gone or
        /// locked out -> (key deleted where it can never work again) the passkey attempt.
        @MainActor
        private func runAutomaticSignIn() async {
            switch await DeviceSignIn.shared.signIn() {
            case .signedIn(let cookie):
                await applySessionCookie(cookie)
            case .noKey, .fallbackToPasskey:
                await runNativePasskey(auto: true)
            case .cancelled(let detail):
                await reportNativeResult(ok: false, auto: true, code: "no_credential", reason: detail)
            case .failed(let detail):
                await reportNativeResult(ok: false, auto: true, code: "failed", reason: detail)
            case .faceIDDisabled:
                // The native "Face ID is turned off" banner is up; the page just shows its form.
                await reportNativeResult(ok: false, auto: true, code: "no_credential", reason: "faceid disabled for app")
            }
        }

        /// The sign-in page's "Sign in with Face ID" button (Jon, 2026-12-19): with a device key on
        /// this phone, Face ID only — no passkey sheet. The passkey (shown in full, as an explicit
        /// tap) only when there's no key, the key is no longer valid, or Face ID changed/locked out.
        /// Never gated by AutoSignInGate: the person asked for it.
        @MainActor
        private func runManualSignIn() async {
            switch await DeviceSignIn.shared.signIn() {
            case .signedIn(let cookie):
                await applySessionCookie(cookie)
            case .noKey, .fallbackToPasskey:
                await runNativePasskey(auto: false)
            case .cancelled(let detail):
                // They tapped, then said no (or the face didn't match): no error text, the form and
                // the button are simply back. Reported as auto so the page — including the web build
                // already deployed — shows nothing (nativeSignInErrorMessage stays silent for auto).
                await reportNativeResult(ok: false, auto: true, code: "no_credential", reason: detail)
            case .failed(let detail):
                await reportNativeResult(ok: false, auto: false, code: "failed", reason: detail)
            case .faceIDDisabled:
                // The native banner explains it (with the Settings button); no second message from the page.
                await reportNativeResult(ok: false, auto: true, code: "no_credential", reason: "faceid disabled for app")
            }
        }

        private func currentSessionCookieValue() async -> String? {
            let cookies = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
            }
            return cookies.first(where: { $0.name == "fw_session" })?.value
        }

        // MARK: - Native passkey registration (brief, after a real device report — see README's
        // "Face ID sign-in fails" section: web-side registration can land a passkey somewhere
        // native assertion can't see, so registration goes native too, via
        // NativePasskeyRegistration.swift).

        private func runNativePasskeyRegistration(csrfToken: String) async {
            guard let webView, let window = webView.window else {
                WebDiagnostics.log.error("no window to anchor the passkey registration ceremony to")
                await reportNativeRegisterResult(ok: false, code: "failed", reason: "no window")
                return
            }
            guard let cookieHeader = await currentSessionCookieHeader(webView: webView) else {
                WebDiagnostics.log.error("registerPasskey — no fw_session cookie in the webview's cookie store")
                await reportNativeRegisterResult(ok: false, code: "failed", reason: "not signed in")
                return
            }
            let registration = NativePasskeyRegistration()
            let outcome = await registration.run(
                cookieHeader: cookieHeader, csrfToken: csrfToken, deviceName: UIDevice.current.name, anchorWindow: window
            )
            switch outcome {
            case .registered(let credentialId):
                await reportNativeRegisterResult(ok: true, code: nil, reason: nil, credentialId: credentialId)
            case .failed(let code, let reason):
                await reportNativeRegisterResult(ok: false, code: code, reason: reason)
            }
        }

        private func currentSessionCookieHeader(webView: WKWebView) async -> String? {
            let cookies = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
            }
            guard let sessionCookie = cookies.first(where: { $0.name == "fw_session" }) else { return nil }
            return "\(sessionCookie.name)=\(sessionCookie.value)"
        }

        private func reportNativeRegisterResult(ok: Bool, code: String?, reason: String?, credentialId: String? = nil) async {
            var payload: [String: Any] = ["ok": ok]
            if let code { payload["code"] = code }
            if let reason { payload["detail"] = reason }
            if let credentialId { payload["credentialId"] = credentialId }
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
        ///
        /// Real-device bug (2026-12-20 09:27, SessionCookieHandoff explains): reloading straight after
        /// setCookie on a cold launch let the page's first `/me` go out without the new session. So:
        /// the server's own cookie (all attributes), stale `fw_session`s deleted, set -> verify with
        /// getAllCookies -> set again, up to ~1s, and only then reload. SignInCookieRetry is the
        /// safety net if the page still comes back unauthorized.
        private func applySessionCookie(_ cookie: HTTPCookie) async {
            lastSignInCookie = cookie
            await injectVerifiedSessionCookie(cookie)
            guard let webView else { return }
            signInCookieRetry.recordSignInReload(at: Date())
            LaunchPhaseLog.mark("reload-after-signin")
            webView.reload()
            NativePushNotifications.requestPermissionAfterSignIn()
        }

        /// The last natively-obtained session cookie, for the one safety-net retry.
        private var lastSignInCookie: HTTPCookie?
        private var signInCookieRetry = SignInCookieRetry()

        private func injectVerifiedSessionCookie(_ cookie: HTTPCookie) async {
            guard let webView else { return }
            let store = webView.configuration.websiteDataStore.httpCookieStore
            for attempt in 1 ... SessionCookieHandoff.maxAttempts {
                await store.setCookie(cookie)
                let (check, stale) = SessionCookieHandoff.check(storeCookies: await store.allCookies(), expectedValue: cookie.value)
                for old in stale { await store.deleteCookie(old) }
                if check.present && check.staleCount == 0 {
                    LaunchPhaseLog.mark("cookie-set", "ok")
                    LaunchPhaseLog.mark("cookie-verified", "attempts=\(attempt)")
                    return
                }
                if attempt < SessionCookieHandoff.maxAttempts {
                    try? await Task.sleep(nanoseconds: SessionCookieHandoff.attemptDelayNanoseconds)
                }
            }
            LaunchPhaseLog.mark("cookie-set", "fail attempts=\(SessionCookieHandoff.maxAttempts)")
        }

        /// The page booted after a native sign-in and `/me` said 401 anyway: put the same cookie
        /// back and reload once — no new Face ID scan.
        private func handlePageUnauthorized() {
            guard let cookie = lastSignInCookie, signInCookieRetry.shouldRetry(unauthorizedAt: Date()) else { return }
            LaunchPhaseLog.mark("signin-cookie-retry")
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.injectVerifiedSessionCookie(cookie)
                LaunchPhaseLog.mark("reload-after-signin", "retry")
                self.webView?.reload()
            }
        }

        /// `reason` is what the page may show as-is — deliberately never the raw NSError: absent
        /// for the automatic attempt (shows nothing) and plain words for a tap, so even the web
        /// build deployed before this change (which displays `reason` verbatim) shows the right
        /// thing. Newer web builds choose their own words from `code`; the raw NSError travels
        /// separately as `detail`, for diagnostics only.
        static func friendlySignInFailure(code: String?) -> String {
            switch code {
            case "unknown_credential":
                return "This Face ID isn't linked to your account any more. Sign in with your password, then set Face ID up again in Profile → Security."
            case "failed":
                return "Face ID sign-in didn't work just now. Please sign in with your password."
            default: // no_credential, not_associated
                return "Face ID isn't set up on this phone yet — sign in with your password, then set it up in Profile → Security."
            }
        }

        private func reportNativeResult(ok: Bool, auto: Bool, code: String?, reason: String?) async {
            var payload: [String: Any] = ["ok": ok, "auto": auto]
            if let code { payload["code"] = code }
            if let reason { payload["detail"] = reason }
            if !ok, !auto { payload["reason"] = Self.friendlySignInFailure(code: code) }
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
            handleNavigationError(error, phase: "didFail")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            webView.scrollView.refreshControl?.endRefreshing()
            handleNavigationError(error, phase: "didFailProvisionalNavigation")
        }

        /// A superseded navigation (our own reloadFromOrigin, pull-to-refresh, a push tap) reports
        /// NSURLErrorCancelled / WebKit 102 for the *old* navigation — not a failure, and before
        /// this it went straight to the error screen. Being offline is shown at once; anything else
        /// before the first render (a connection dropped, timed out, TLS hiccup on a cold network
        /// path) climbs the same automatic recovery ladder as the watchdog first.
        private func handleNavigationError(_ error: Error, phase: String) {
            let nsError = error as NSError
            let detail = "\(nsError.domain) code=\(nsError.code): \(nsError.localizedDescription)"
            LaunchPhaseLog.mark("nav-error-\(phase)", detail)
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return }
            guard !hasRenderedOnce else {
                // Mid-session (e.g. pull-to-refresh offline): the page already on screen stays.
                WebDiagnostics.log.error("\(phase, privacy: .public) after first render: \(detail, privacy: .public)")
                return
            }
            let offline = nsError.domain == NSURLErrorDomain
                && [NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff].contains(nsError.code)
            if offline || recoveryStep >= 2 {
                fail(reason: "\(phase): \(detail)")
            } else {
                advanceRecovery(trigger: "\(phase) \(nsError.code)")
            }
        }

        /// WebKit's content process (where the actual page runs) can be killed independently of
        /// the app itself — leaving the WKWebView alive but showing nothing, forever, unless this
        /// reloads it. Production evidence (2026-12-18 12:11:39, Jon's first launch after
        /// install): the first `GET /` was never followed by the page's own `/api/v1/me`, then a
        /// second fresh `GET /` 1.8s later loaded normally — exactly this path's signature.
        /// "Record a voice message": grants the microphone to the app's own site without WebKit's
        /// extra in-page prompt (iOS's own one-time microphone permission still applies on top,
        /// via NSMicrophoneUsageDescription). Anything else — another origin, an iframe, the
        /// camera — is denied. See MediaCapturePolicy for the rules.
        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            let allowed = MediaCapturePolicy.shouldGrant(
                originProtocol: origin.protocol,
                originHost: origin.host,
                originPort: origin.port,
                isMicrophoneOnly: type == .microphone,
                isMainFrame: frame.isMainFrame,
                appBaseURL: AppConfig.baseURL
            )
            decisionHandler(allowed ? .grant : .deny)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            LaunchPhaseLog.mark("content-process-terminated", hasRenderedOnce ? "after-render" : "before-render")
            WebDiagnostics.log.error("webContentProcessDidTerminate — recovering")
            LaunchDiagnosticsUploader.send(reason: "content-process-terminated")
            if hasRenderedOnce {
                startLoad()
            } else {
                // Before the first render, go straight to a brand-new web view.
                if recoveryStep == 0 { recoveryStep = 1 }
                advanceRecovery(trigger: "content-process-terminated")
            }
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in signInBridge.cookieStoreDidChange(cookieStore) }
            // DeviceSignIn: a new session (any sign-in — web password/TOTP form, native passkey)
            // mints the Face ID key; the session cookie vanishing is a sign-out.
            cookieStore.getAllCookies { cookies in
                let value = cookies.first(where: { $0.name == "fw_session" })?.value
                Task { @MainActor in
                    DeviceSignIn.shared.cookieJarChanged(sessionValue: value)
                    // A new sign-in registers this phone's push token for whoever it is.
                    NativePushNotifications.sessionCookieObserved(value)
                }
            }
        }
    }
}

/// Holds whichever WKWebView is current, full-size, and reports the first moment it is actually
/// in a window. The first load waits for that (brief: "the WKWebView added before the window is
/// key") — WebKit treats a web view outside any window as hidden and may throttle or skip its
/// first paint; makeUIView runs before SwiftUI has put this view in the window at all.
final class WebViewHost: UIView {
    /// Exactly apps/web/index.html's inline anti-flash background: #faf6ef light, #201a14 dark.
    static let pageFirstPaint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x20 / 255, green: 0x1A / 255, blue: 0x14 / 255, alpha: 1)
            : UIColor(red: 0xFA / 255, green: 0xF6 / 255, blue: 0xEF / 255, alpha: 1)
    }

    var onFirstWindow: (() -> Void)?
    private var reportedWindow = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !reportedWindow else { return }
        reportedWindow = true
        onFirstWindow?()
    }

    func embed(_ webView: WKWebView) {
        subviews.forEach { $0.removeFromSuperview() }
        webView.frame = bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(webView)
    }
}

/// WKUserContentController retains its message handlers strongly; this breaks the
/// controller -> Coordinator cycle so a replaced WKWebView (and its controller) can deallocate.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
