import Foundation
import OSLog
import UIKit
import UserNotifications

/// Native push (APNs) replacing web push *inside this app* (brief) — the web app's own
/// service-worker-based push ("loves-and-push") is unaffected for anyone using Safari/the PWA;
/// this only covers notifications while using the native container app, which can't run a
/// service worker at all.
@MainActor
enum NativePushNotifications {
    static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "push")
    private static let hasRequestedKey = "fw.hasRequestedPushPermission"

    /// Brief: "Ask once, after sign-in... Your call; justify it." Chose automatic, right after a
    /// real sign-in succeeds (not at cold launch) — Jon already knows this app sends
    /// notifications (today's web-push "loves-and-push" feature trained that expectation), so a
    /// native re-ask isn't introducing a surprising new concept, and "right after signing in"
    /// satisfies the HIG's "ask with context, not at first launch" without needing a bespoke
    /// pre-prompt screen. Gated to once per install regardless of how many sign-ins happen —
    /// iOS itself would silently no-op a repeat `requestAuthorization` call anyway, but this
    /// avoids even trying. The brief's explicit `{type:'enableNotifications'}` message is also
    /// wired to this same underlying call (`requestPermissionExplicitly`), so 504 can add a
    /// friendlier in-app pre-prompt later with zero native change.
    static func requestPermissionAfterSignIn() {
        guard !UserDefaults.standard.bool(forKey: hasRequestedKey) else {
            // Already asked on an earlier sign-in: a token that arrived while signed out (or
            // whose upload failed) goes up now that there's a session again.
            submitLatestTokenIfAny()
            return
        }
        requestPermission()
    }

    /// The most recent APNs token this launch, kept so it can be (re)submitted once a session
    /// exists — APNs can hand it over before anyone has signed in. Also shown to the page
    /// (window.FamilyWindowNative.apnsToken) so Sign out can name it in /auth/logout and the server
    /// stops this person's notifications on this phone.
    private(set) static var latestTokenHex: String? {
        didSet { if latestTokenHex != oldValue { NotificationCenter.default.post(name: tokenChanged, object: nil) } }
    }
    nonisolated static let tokenChanged = Notification.Name("fw.apnsTokenChanged")
    private static var sessionTracker = PushSessionTracker()

    /// Every cookie-jar change (WebContainerView.Coordinator): a NEW session — someone just signed
    /// in — re-registers this phone's token for them (PushSessionTracker explains why).
    static func sessionCookieObserved(_ sessionValue: String?) {
        guard sessionTracker.shouldResubmit(sessionValue: sessionValue) else { return }
        submitLatestTokenIfAny()
    }

    /// Apple: call registerForRemoteNotifications on *every* launch — the token can change
    /// (restore, reinstall, OS update), and the first version only ever registered once, right
    /// after the permission prompt, so a changed token was never sent again. Cheap and silent:
    /// it never prompts, and does nothing unless permission was already granted.
    static func refreshRegistrationAtLaunch() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            Task { @MainActor in UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    private static func submitLatestTokenIfAny() {
        guard let latestTokenHex else { return }
        Task { await submit(deviceTokenHex: latestTokenHex) }
    }

    static func requestPermissionExplicitly() {
        requestPermission()
    }

    private static func requestPermission() {
        UserDefaults.standard.set(true, forKey: hasRequestedKey)
        // `log` is captured into a local here, on this MainActor-isolated call site, rather than
        // referenced from inside the completion closure below — that closure is `@Sendable` and
        // non-isolated, so accessing the MainActor-isolated static property `log` directly from
        // it is a compiler warning (main-actor isolation can't be proven at that call site, even
        // though `Logger` itself is just a plain Sendable value).
        let logger = log
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error {
                logger.error("requestAuthorization failed: \(error.localizedDescription, privacy: .public)")
            }
            guard granted else {
                logger.notice("push permission denied")
                return
            }
            Task { @MainActor in UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    /// Called from AppDelegate once APNs hands back a real device token.
    static func didRegister(deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        latestTokenHex = hex
        Task { await submit(deviceTokenHex: hex) }
    }

    static func didFailToRegister(error: Error) {
        log.error("didFailToRegisterForRemoteNotifications: \(error.localizedDescription, privacy: .public)")
    }

    /// Which APNs host the server must use for this install's token — read from the
    /// `aps-environment` the app was actually signed with (ApsEnvironment explains why that, and
    /// not `#if DEBUG`, is the source of truth). Read once; it can't change while running.
    private static let environment: String = {
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
        #if targetEnvironment(simulator)
        let isSimulator = true
        #else
        let isSimulator = false
        #endif
        #if DEBUG
        let isDebug = true
        #else
        let isDebug = false
        #endif
        return ApsEnvironment.environment(profileData: profile, isSimulator: isSimulator, isDebugBuild: isDebug)
    }()

    private static func submit(deviceTokenHex: String) async {
        guard let (cookieHeader, csrfToken) = await CurrentSession.current() else {
            log.notice("no active session yet — device token not submitted (will retry next time a sign-in completes)")
            return
        }
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/me/apns-tokens"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(csrfToken, forHTTPHeaderField: "X-CSRF-Token")
        request.httpBody = try? JSONEncoder().encode([
            "deviceToken": deviceTokenHex,
            "environment": environment,
            "deviceName": UIDevice.current.name,
        ])
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                log.error("apns-tokens POST failed: \(status) \(String(data: data, encoding: .utf8) ?? "", privacy: .public)")
                return
            }
            log.notice("apns device token registered (\(environment, privacy: .public))")
        } catch {
            log.error("apns-tokens POST network error: \(error.localizedDescription, privacy: .public)")
        }
    }
}
