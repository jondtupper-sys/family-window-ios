import Foundation
import LocalAuthentication
import OSLog
import UIKit

/// "Straight to Face ID" (Jon, 2026-12-18): opening the app signed out should show only the Face ID
/// animation and sign him in. The native passkey path (NativePasskeyAuth) always gets iOS's own
/// "Use Passkey" sheet first, needing a tap, and no app can skip it. A Keychain item protected with
/// `.biometryCurrentSet` can be read with nothing but Face ID — so after a normal sign-in in the
/// app, this mints a **device sign-in key** (`POST /api/v1/me/device-signin-keys`, server-side
/// threat model in ../family-window/docs/security.md "Device sign-in keys"), keeps it behind Face ID
/// (DeviceSigninKeyStore), and on a later signed-out launch or return to the foreground trades it at
/// `POST /api/v1/auth/device-signin` for an ordinary session cookie. The passkey (and
/// password + TOTP) stay as the way to set it up and as the fallback.
///
/// One instance for the process (`shared`): the key, the auto-attempt gate and the mint tracker
/// all outlive any single WKWebView (WebContainerView.Coordinator swaps those during recovery).
/// Every step leaves a LaunchPhaseLog mark — that's what reaches the server's diagnostics endpoint
/// from Jon's real phone. The secret is never logged anywhere.
@MainActor
final class DeviceSignIn {
    static let shared = DeviceSignIn()
    /// Posted whenever `keyId` changes, so the web view's `window.FamilyWindowNative.deviceSignInKeyId`
    /// can be kept current (WebContainerView.Coordinator.refreshDeviceSignInBridge).
    nonisolated static let keyIdChanged = Notification.Name("fw.deviceSignInKeyIdChanged")

    private static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "device-signin")
    static let faceIDReason = "Sign in to Family Window"
    static let enrolReason = "Turn on Face ID to sign in to Family Window next time"

    enum Outcome {
        /// The `fw_session` cookie exactly as the server set it (SessionCookieHandoff).
        case signedIn(cookie: HTTPCookie)
        /// No key on this phone — the caller runs the existing automatic passkey attempt.
        case noKey
        /// The key couldn't be used (Face ID gone/locked out, or the server says it's no longer
        /// valid) — the caller falls back to the automatic passkey attempt.
        case fallbackToPasskey
        /// The person cancelled, or the face didn't match: stay on the sign-in page, nothing else on top.
        case cancelled(detail: String)
        /// A network/server problem; the key is kept for next time.
        case failed(detail: String)
        /// Face ID is switched off for this app (-6): the key is kept and FaceIDOffNotice is up.
        /// Deliberately NOT a fall-back to the passkey sheet — that silent swap is what hid the
        /// problem on Jon's phone.
        case faceIDDisabled
    }

    /// The stored key's id (never the secret), or nil. Loaded off the main thread by `prepare`.
    private(set) var keyId: String? {
        didSet { if keyId != oldValue { NotificationCenter.default.post(name: Self.keyIdChanged, object: nil) } }
    }
    private var prepared: Task<Void, Never>?
    /// A key left behind by a previous install (Keychain items survive deleting the app). Deleted
    /// locally at once; revoked server-side after the next sign-in, when there's a session to do it with.
    private var orphanedKeyId: String?
    private var gate = AutoSignInGate()
    private var mintTracker = DeviceKeyMintTracker()
    private var enrolPrompt = FaceIDEnrolPrompt()
    /// The session the device key itself just produced — never offered Face ID (it already has it).
    private var faceIDSessionValue: String?
    private var offerShownThisLaunch = false
    private static let offerSnoozeKey = "fw.faceIdOfferSnoozedUntil"
    /// The context that passed the "turn on Face ID" ask for a session, kept so a retry after a
    /// network failure mints without asking again (at most one ask per sign-in).
    private var approvedEnrol: (sessionValue: String, context: LAContext)?

    /// Called once from FamilyWindowApp.init. Keychain work happens off the main thread — nothing
    /// Keychain-shaped may delay the first frame of a first launch.
    func prepare(firstLaunchAfterInstall: Bool) {
        guard prepared == nil else { return }
        prepared = Task { [weak self] in
            let (leftover, reinstallLookup, lookup) = await Task.detached(priority: .utility) {
                () -> (String?, DeviceSigninKeyStore.Lookup?, DeviceSigninKeyStore.Lookup) in
                var leftover: String?
                var reinstallLookup: DeviceSigninKeyStore.Lookup?
                if firstLaunchAfterInstall {
                    // Brief: "Keychain items survive app deletion (precedent: the stale
                    // credential-hint bug fixed in 6abc53d). On firstLaunchAfterInstall, delete
                    // any leftover device key." Both items, whatever lookup() found.
                    let found = DeviceSigninKeyStore.lookup()
                    if case .present(let id) = found.presence { leftover = id }
                    DeviceSigninKeyStore.delete()
                    reinstallLookup = found
                }
                return (leftover, reinstallLookup, DeviceSigninKeyStore.lookup())
            }.value
            guard let self else { return }
            if let reinstallLookup, reinstallLookup.presence != .none {
                LaunchPhaseLog.mark("key-deleted", "reason=reinstall id=\(reinstallLookup.idStatus) protected=\(reinstallLookup.protectedStatus)")
            }
            self.orphanedKeyId = leftover
            switch lookup.presence {
            case .present(let id):
                self.keyId = id
                LaunchPhaseLog.mark("device-key", "present")
            case .orphanDeleteProtected:
                self.keyId = nil
                LaunchPhaseLog.mark("key-deleted", "reason=no-id-item protected=\(lookup.protectedStatus)")
                LaunchPhaseLog.mark("device-key", "none status=\(lookup.idStatus)")
            case .none:
                self.keyId = nil
                LaunchPhaseLog.mark("device-key", "none status=\(lookup.idStatus) protected=\(lookup.protectedStatus)")
            }
        }
    }

    // MARK: - When the automatic attempt may run (AutoSignInGate explains the 14:50:06 bug)

    /// First sight of the cookie jar for this process (WebContainerView.Coordinator.init).
    func snapshotAtLaunch(sessionValue: String?) {
        mintTracker.snapshotAtLaunch(sessionValue: sessionValue)
        gate.observeSessionCookie(present: sessionValue != nil)
    }

    func takePageRequestedAttempt(sessionCookiePresent: Bool) -> Bool {
        gate.takePageRequestedAttempt(sessionCookiePresent: sessionCookiePresent)
    }

    func enteredForeground() {
        gate.enteredForeground()
    }

    func takeForegroundAttempt() -> Bool {
        gate.takeForegroundAttempt()
    }

    /// The page's `{type:'signedOutByUser'}` — an explicit Sign out. Makes sure no automatic
    /// attempt pops up on the sign-in page that follows. The key is KEPT (DeviceKeyEvent: Jon,
    /// 2026-12-19, "like banking apps"), so the next cold launch / foreground goes straight to Face ID.
    func userSignedOut() {
        gate.userSignedOut()
        LaunchPhaseLog.mark("signed-out-by-user", keyId == nil ? "no key" : "key kept")
    }

    /// Profile -> Security removed a key; if it's this phone's, drop the local copy now rather
    /// than finding out from `device_key_invalid` at the next Face ID.
    func keyRemovedInProfile(keyId removed: String) {
        guard DeviceKeyEvent.removedInProfile(thisPhone: removed == keyId).deletesLocalKey else { return }
        deleteLocalKey(reason: "removed-in-profile")
    }

    /// Every cookie-jar change (WebContainerView.Coordinator.cookiesDidChange). Detects a sign-out
    /// by the session cookie disappearing (also catches a web build without `signedOutByUser`), and
    /// mints a key for a brand-new session if this phone has none.
    func cookieJarChanged(sessionValue: String?) {
        if gate.observeSessionCookie(present: sessionValue != nil) {
            // A sign-out: the gate is now disarmed; the key stays (DeviceKeyEvent.sessionCookieRemoved).
            LaunchPhaseLog.mark("signed-out-detected", "session cookie removed")
            return
        }
        guard let sessionValue else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.prepared?.value
            // Once per new session; whether to offer (key already here, Face ID sign-in, snoozed, …)
            // is FaceIDOfferPolicy's call, so every suppression shows up in the diagnostics.
            guard self.mintTracker.shouldMint(sessionValue: sessionValue, keyAlreadyStored: false) else { return }
            await self.offerAfterSignIn(sessionValue: sessionValue)
        }
    }

    // MARK: - Sign in with the key

    /// Brief: "If a key exists, read it with an LAContext whose localizedReason is 'Sign in to
    /// Family Window'. That shows only the Face ID animation. Then call /auth/device-signin."
    func signIn() async -> Outcome {
        await prepared?.value
        guard keyId != nil else { return .noKey }
        LaunchPhaseLog.mark("key-present")

        let context = LAContext()
        context.localizedReason = Self.faceIDReason
        // No "Enter Password" button on the Face ID failure sheet: the fallback for this app is
        // its own sign-in page (passkey or password + code), not the device passcode.
        context.localizedFallbackTitle = ""

        // Only "this phone genuinely can't do Face ID" stops here (FaceIDPrecheck); -6 and the rest
        // go on to evaluatePolicy, whose own answer is the one that counts.
        var canError: NSError?
        if !context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &canError),
           FaceIDPrecheck.definitelyUnavailable(canEvaluateCode: canError?.code) {
            let code = canError?.code ?? 0
            LaunchPhaseLog.mark("faceid-fail", "unavailable LAError=\(code)")
            return handle(decision: DeviceSignInFaceIDDecision.forLAErrorCode(code), laCode: code)
        }

        LaunchPhaseLog.mark("faceid-start")
        do {
            // Evaluated explicitly (rather than letting the Keychain read prompt by itself) to get
            // a real LAError code for the diagnostics; the read below reuses this already-passed
            // context, so Face ID runs once.
            _ = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: Self.faceIDReason)
            LaunchPhaseLog.mark("faceid-ok")
        } catch {
            let code = (error as NSError).code
            let decision = DeviceSignInFaceIDDecision.forLAErrorCode(code)
            LaunchPhaseLog.mark(decision == .cancelled ? "faceid-cancel" : "faceid-fail", "LAError=\(code)")
            return handle(decision: decision, laCode: code)
        }

        let stored: DeviceSigninKeyStore.StoredKey
        switch DeviceSigninKeyStore.read(using: context) {
        case .key(let key):
            stored = key
        case .notFound:
            deleteLocalKey(reason: "not-found")
            return .fallbackToPasskey
        case .unreadable(let status):
            // With .biometryCurrentSet this is what a changed Face ID enrolment looks like.
            deleteLocalKey(reason: "unreadable status=\(status)")
            return .fallbackToPasskey
        }

        do {
            let cookie = try await exchange(stored)
            faceIDSessionValue = cookie.value
            LaunchPhaseLog.mark("device-signin-ok")
            return .signedIn(cookie: cookie)
        } catch DeviceSignInError.keyInvalid {
            LaunchPhaseLog.mark("device-signin-failed", "code=device_key_invalid")
            deleteLocalKey(reason: "server-invalid")
            return .fallbackToPasskey
        } catch {
            let detail = "\(error)"
            LaunchPhaseLog.mark("device-signin-failed", detail)
            return .failed(detail: detail)
        }
    }

    private func handle(decision: DeviceSignInFaceIDDecision, laCode: Int) -> Outcome {
        switch decision {
        case .proceed: // not reachable from an error code; treated as a plain failure
            return .failed(detail: "LAError=\(laCode)")
        case .cancelled, .failedKeepKey:
            return .cancelled(detail: "LAError=\(laCode)")
        case .fallbackKeepKey:
            return .fallbackToPasskey
        case .fallbackDeleteKey:
            deleteLocalKey(reason: "biometry-unavailable LAError=\(laCode)")
            return .fallbackToPasskey
        case .disabledShowNotice:
            FaceIDOffNotice.shared.show(context: "sign-in LAError=\(laCode)")
            return .faceIDDisabled
        }
    }

    private enum DeviceSignInError: Error, CustomStringConvertible {
        case keyInvalid
        case http(Int)
        case noCookie
        var description: String {
            switch self {
            case .keyInvalid: return "device_key_invalid"
            case .http(let status): return "HTTP \(status)"
            case .noCookie: return "no fw_session cookie in response"
            }
        }
    }

    private func exchange(_ stored: DeviceSigninKeyStore.StoredKey) async throws -> HTTPCookie {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/auth/device-signin"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Same as NativePasskeyAuth: checkOrigin only rejects a present, mismatched Origin; sending
        // the real one is unambiguous.
        request.setValue(AppConfig.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONEncoder().encode(["keyId": stored.keyId, "key": stored.key])
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeviceSignInError.http(0) }
        if DeviceSignInServerResponse.isDeviceKeyInvalid(status: http.statusCode, body: data) { throw DeviceSignInError.keyInvalid }
        guard (200 ..< 300).contains(http.statusCode) else { throw DeviceSignInError.http(http.statusCode) }
        guard let url = http.url, let fields = http.allHeaderFields as? [String: String],
              let cookie = SessionCookieHandoff.sessionCookie(fromResponseHeaders: fields, url: url)
        else { throw DeviceSignInError.noCookie }
        return cookie
    }

    // MARK: - Minting (brief: "after any successful sign-in inside the native app ... with no key stored yet")

    /// How a server mint + Keychain store ended (shared by the offer and Profile paths).
    enum MintOutcome: Equatable {
        case minted
        /// 403 reauth_required: the session isn't a fresh full sign-in (Profile, long after signing in).
        case reauthRequired
        case failed
    }

    /// Right after a sign-in (a session this launch hadn't seen): the "Sign in with Face ID next
    /// time?" card (FaceIDOfferSheet), when FaceIDOfferPolicy says so. "Turn on Face ID" runs the
    /// enrol (Apple's one-time permission prompt the first time, then Face ID), mints and stores the
    /// key with that same context, and shows "Face ID is on ✓". "Not now" snoozes for 30 days.
    private func offerAfterSignIn(sessionValue: String) async {
        let header = "fw_session=\(sessionValue)"
        // A network failure earlier this session already passed Face ID: just retry the mint,
        // quietly (the card closed when the first try failed).
        if let approved = approvedEnrol, approved.sessionValue == sessionValue {
            _ = await mintAndStore(sessionCookieHeader: header, sessionValue: sessionValue, context: approved.context)
            return
        }

        let context = Self.enrolContext()
        var canError: NSError?
        let canEvaluate = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &canError)
        let decision = FaceIDOfferPolicy.decide(
            sessionFromFaceID: sessionValue == faceIDSessionValue,
            keyStored: keyId != nil,
            canEvaluateCode: canEvaluate ? nil : canError?.code,
            shownThisLaunch: offerShownThisLaunch,
            noticeVisible: FaceIDOffNotice.shared.isVisible,
            snoozedUntil: UserDefaults.standard.object(forKey: Self.offerSnoozeKey) as? Date,
            now: Date()
        )
        if case .suppress(let reason) = decision {
            LaunchPhaseLog.mark("faceid-offer-suppressed", "reason=\(reason)")
            return
        }

        offerShownThisLaunch = true
        LaunchPhaseLog.mark("faceid-offer-shown")
        guard await FaceIDOffer.shared.ask() else {
            UserDefaults.standard.set(FaceIDOfferPolicy.snoozeUntil(from: Date()), forKey: Self.offerSnoozeKey)
            LaunchPhaseLog.mark("faceid-offer-declined", "snoozed 30 days")
            return
        }
        LaunchPhaseLog.mark("faceid-offer-accepted")

        switch await evaluateEnrol(context: context, canError: canError) {
        case .mint:
            approvedEnrol = (sessionValue, context)
            if await mintAndStore(sessionCookieHeader: header, sessionValue: sessionValue, context: context) == .minted {
                FaceIDOffer.shared.confirmThenDismiss()
            } else {
                FaceIDOffer.shared.dismiss()
            }
        case .declined:
            FaceIDOffer.shared.dismiss()
        case .declinedShowNotice:
            FaceIDOffer.shared.dismiss()
            FaceIDOffNotice.shared.show(context: "offer")
        }
    }

    /// Profile -> Security's "Turn on Face ID for this iPhone" (the page's
    /// `{type:'enableFaceIDSignIn'}`): the person asked, so no offer card, snooze or once-a-launch
    /// rule — straight to Face ID. Answers with a code the page turns into words
    /// (apps/web nativeFaceIDEnrolErrorMessage).
    func enrolFromProfile(sessionValue: String?) async -> (ok: Bool, code: String?) {
        await prepared?.value
        if keyId != nil { return (true, nil) }
        guard let sessionValue else { return (false, "failed") }
        let context = Self.enrolContext()
        var canError: NSError?
        if !context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &canError),
           FaceIDPrecheck.definitelyUnavailable(canEvaluateCode: canError?.code) {
            LaunchPhaseLog.mark("key-mint-skipped", "profile: no Face ID LAError=\(canError?.code ?? 0)")
            return (false, "unavailable")
        }
        LaunchPhaseLog.mark("faceid-enrol-from-profile")
        switch await evaluateEnrol(context: context, canError: canError) {
        case .declined:
            return (false, "cancelled")
        case .declinedShowNotice:
            FaceIDOffNotice.shared.show(context: "profile")
            return (false, "denied")
        case .mint:
            switch await mintAndStore(sessionCookieHeader: "fw_session=\(sessionValue)", sessionValue: sessionValue, context: context) {
            case .minted: return (true, nil)
            case .reauthRequired: return (false, "reauth_required")
            case .failed: return (false, "failed")
            }
        }
    }

    private static func enrolContext() -> LAContext {
        let context = LAContext()
        context.localizedReason = enrolReason
        context.localizedFallbackTitle = ""
        return context
    }

    /// The Face ID step of turning it on — Apple's one-time "Allow Face ID?" prompt the first time.
    /// Real-device bug this keeps fixed (build 57e550a): never gate this on canEvaluatePolicy's -6,
    /// which iOS answers before the app has ever asked; only evaluatePolicy makes iOS ask.
    private func evaluateEnrol(context: LAContext, canError: NSError?) async -> FaceIDEnrolPrompt.Result {
        LaunchPhaseLog.mark("faceid-permission-prompt", canError.map { "canEvaluate LAError=\($0.code)" } ?? "canEvaluate ok")
        var code: Int?
        do {
            _ = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: Self.enrolReason)
        } catch {
            code = (error as NSError).code
        }
        LaunchPhaseLog.mark("faceid-permission-result", code.map { "LAError=\($0)" } ?? "ok")
        return enrolPrompt.record(laErrorCode: code)
    }

    /// Server mint + Keychain store, using the context that already passed Face ID. A key is only
    /// ever minted after Face ID has passed — one Face ID can't open would just be an orphan.
    private func mintAndStore(sessionCookieHeader: String, sessionValue: String, context: LAContext) async -> MintOutcome {
        do {
            let csrfToken = try await Self.fetchCsrfToken(cookieHeader: sessionCookieHeader)
            var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/me/device-signin-keys"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(csrfToken, forHTTPHeaderField: "X-CSRF-Token")
            request.setValue(sessionCookieHeader, forHTTPHeaderField: "Cookie")
            request.httpBody = try JSONEncoder().encode(["deviceName": UIDevice.current.name])
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 403 {
                // reauth_required: this session isn't a fresh full sign-in (e.g. it came from a
                // device key, or is too old) — expected and final for this session; no retry.
                LaunchPhaseLog.mark("key-mint-refused", "HTTP 403")
                approvedEnrol = nil
                return .reauthRequired
            }
            guard (200 ..< 300).contains(status) else { throw DeviceSignInError.http(status) }
            struct Minted: Decodable { var id: String; var key: String }
            let minted = try JSONDecoder().decode(Minted.self, from: data)

            let stored = DeviceSigninKeyStore.StoredKey(keyId: minted.id, key: minted.key)
            let saved = await Task.detached(priority: .userInitiated) { DeviceSigninKeyStore.save(stored, context: context) }.value
            LaunchPhaseLog.mark("key-store", "save=\(saved.protectedStatus) id=\(saved.idStatus)")
            guard saved.ok else {
                LaunchPhaseLog.mark("key-store-failed", "save=\(saved.protectedStatus) id=\(saved.idStatus)")
                await Self.revokeOnServer(keyId: minted.id, cookieHeader: sessionCookieHeader, csrfToken: csrfToken)
                return .failed
            }
            keyId = minted.id
            approvedEnrol = nil
            LaunchPhaseLog.mark("key-minted")
            if let orphan = orphanedKeyId {
                orphanedKeyId = nil
                await Self.revokeOnServer(keyId: orphan, cookieHeader: sessionCookieHeader, csrfToken: csrfToken)
            }
            return .minted
        } catch {
            LaunchPhaseLog.mark("key-mint-failed", "\(error)")
            mintTracker.allowRetry(sessionValue: sessionValue)
            return .failed
        }
    }

    /// Best effort (404 for someone else's or an already-revoked key is fine).
    private static func revokeOnServer(keyId: String, cookieHeader: String, csrfToken: String) async {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/me/device-signin-keys/\(keyId)"))
        request.httpMethod = "DELETE"
        request.setValue(csrfToken, forHTTPHeaderField: "X-CSRF-Token")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode ?? 0
        LaunchPhaseLog.mark("key-revoked-on-server", "HTTP \(status)")
    }

    private static func fetchCsrfToken(cookieHeader: String) async throws -> String {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/me"))
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(status) else { throw DeviceSignInError.http(status) }
        struct MeResponse: Decodable { var csrfToken: String }
        return try JSONDecoder().decode(MeResponse.self, from: data).csrfToken
    }

    /// True when `GET /me` says signed out (401), or there's no session cookie at all. A network
    /// error counts as "don't know" -> false, so a flaky connection never pops Face ID unasked.
    static func isSignedOut(sessionValue: String?) async -> Bool {
        guard let sessionValue else { return true }
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/me"))
        request.setValue("fw_session=\(sessionValue)", forHTTPHeaderField: "Cookie")
        request.timeoutInterval = 10
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 401
    }

    // MARK: -

    private func deleteLocalKey(reason: String) {
        let hadKey = keyId != nil
        keyId = nil
        // Synchronous on purpose (one fast SecItemDelete, never on the first-frame path): a
        // detached delete could land *after* the save of a key minted by a quick sign-in straight
        // after this sign-out, wiping the new key.
        DeviceSigninKeyStore.delete()
        if hadKey { LaunchPhaseLog.mark("key-deleted", "reason=\(reason)") }
        Self.log.notice("device sign-in key deleted (\(reason, privacy: .public))")
    }
}
