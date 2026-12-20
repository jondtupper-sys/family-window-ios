import Foundation
import LocalAuthentication

/// The pure, OS-call-free decisions behind "straight to Face ID" (DeviceSignIn.swift) — kept in
/// FamilyWindowShared only so FamilyWindowShareTests can compile and test them headlessly; the
/// Share Extension itself never uses any of this (it never signs in, and never sees the device
/// sign-in key, which lives in an access group only the container app has).

/// What to do after the Face ID prompt (LAContext.evaluatePolicy) for a stored device sign-in key.
enum DeviceSignInFaceIDDecision: Equatable {
    /// Face matched — read the key and exchange it.
    case proceed
    /// The person said no (Cancel, swiped away, app/system interrupted). Leave them on the
    /// sign-in page with NOTHING else popping up — in particular no automatic passkey sheet, which
    /// would just ask the same question again.
    case cancelled
    /// Face didn't match. Keep the key (it's fine; the face wasn't) and, like a cancel, don't stack
    /// a passkey sheet on top — the person can tap "Sign in with Face ID" or use their password.
    case failedKeepKey
    /// Face ID can't run right now (locked out after too many tries, or an odd transient state) but
    /// the key is still good for later: fall back to the passkey attempt, which can use the passcode.
    case fallbackKeepKey
    /// Face ID is gone from this phone (no faces enrolled, no passcode): a `.biometryCurrentSet`
    /// item can never be read again. Delete it and fall back to the passkey.
    case fallbackDeleteKey
    /// -6 biometryNotAvailable: on a phone that HAS Face ID this means Face ID is switched off for
    /// this app (Settings › Apps › Family Window › Face ID), or iOS hasn't asked yet. Keep the key
    /// (it works again the moment the switch is on) and show the "Face ID is turned off" notice —
    /// never a silent fall-back to the passkey sheet (real-device bug, 2026-12-19: -6 was treated as
    /// "Face ID gone", so every sign-in quietly skipped Face ID).
    case disabledShowNotice

    /// `code` is the LAError code from evaluatePolicy, or nil on success.
    static func forLAErrorCode(_ code: Int?) -> DeviceSignInFaceIDDecision {
        guard let code else { return .proceed }
        switch LAError.Code(rawValue: code) {
        case .userCancel, .appCancel, .systemCancel, .userFallback:
            return .cancelled
        case .authenticationFailed:
            return .failedKeepKey
        case .biometryNotAvailable:
            return .disabledShowNotice
        case .biometryNotEnrolled, .passcodeNotSet:
            return .fallbackDeleteKey
        default: // .biometryLockout, .notInteractive, .invalidContext, anything newer
            return .fallbackKeepKey
        }
    }
}

/// Whether a code from `canEvaluatePolicy` is a reason not to even try. Real-device bug (build
/// 57e550a, 2026-12-19): minting was gated on canEvaluatePolicy, which returned -6 on Jon's phone
/// before the app had ever evaluated a policy — so iOS's one-time "Allow Face ID?" prompt was
/// never reached, Family Window never appeared under Face ID & Passcode › Other Apps, and no key
/// was ever stored. Only "this phone genuinely can't do Face ID" skips; -6 and everything else go
/// on to `evaluatePolicy`, which is what makes iOS ask (and tells us for certain if it's denied).
enum FaceIDPrecheck {
    static func definitelyUnavailable(canEvaluateCode code: Int?) -> Bool {
        guard let code else { return false }
        switch LAError.Code(rawValue: code) {
        case .biometryNotEnrolled, .passcodeNotSet:
            return true
        default:
            return false
        }
    }
}

/// When to show the "Sign in with Face ID next time?" offer (FaceIDOfferSheet.swift) — Jon,
/// 2026-12-20: "When somebody signs in with iPhone, I want it to ask if they want to enable Face ID.
/// I don't want them to go through the menu and Security. As easy as possible." Only straight after
/// a real sign-in (password + code, invite, passkey — the caller only asks for a session this
/// launch hadn't seen), and never on top of anything or more than needed.
enum FaceIDOfferPolicy {
    /// "Not now" snoozes the offer on this phone for 30 days; Profile -> Security still works any time.
    static let snoozeSeconds: TimeInterval = 30 * 24 * 60 * 60

    enum Decision: Equatable {
        case offer
        /// The reason goes to the diagnostics as `faceid-offer-suppressed reason=<reason>`.
        case suppress(reason: String)
    }

    static func decide(
        sessionFromFaceID: Bool,
        keyStored: Bool,
        canEvaluateCode: Int?,
        shownThisLaunch: Bool,
        noticeVisible: Bool,
        snoozedUntil: Date?,
        now: Date
    ) -> Decision {
        if sessionFromFaceID { return .suppress(reason: "faceid-signin") }
        if keyStored { return .suppress(reason: "key-present") }
        if FaceIDPrecheck.definitelyUnavailable(canEvaluateCode: canEvaluateCode) {
            return .suppress(reason: "no-faceid LAError=\(canEvaluateCode ?? 0)")
        }
        if shownThisLaunch { return .suppress(reason: "shown-this-launch") }
        if noticeVisible { return .suppress(reason: "notice-visible") }
        if let snoozedUntil, now < snoozedUntil { return .suppress(reason: "snoozed") }
        return .offer
    }

    static func snoozeUntil(from now: Date) -> Date {
        now.addingTimeInterval(snoozeSeconds)
    }
}

/// The "Turn on Face ID to sign in to Family Window next time" ask that comes right after a sign-in
/// with no key stored: at most once per sign-in (DeviceKeyMintTracker already sees each new session
/// once), and after a "no" (cancel, mismatch, denied) never again for the rest of this launch — the
/// next launch's sign-in asks again.
struct FaceIDEnrolPrompt {
    private(set) var declinedThisLaunch = false

    var mayAsk: Bool { !declinedThisLaunch }

    enum Result: Equatable {
        /// Face ID passed — mint and store the key.
        case mint
        /// Don't mint; quietly. Asked again on a later launch's sign-in.
        case declined
        /// Face ID is off for this app: don't mint, and show the notice with the Settings button.
        case declinedShowNotice
    }

    /// `code` is the LAError code from that evaluatePolicy, or nil on success.
    mutating func record(laErrorCode code: Int?) -> Result {
        guard let code else { return .mint }
        declinedThisLaunch = true
        return LAError.Code(rawValue: code) == .biometryNotAvailable ? .declinedShowNotice : .declined
    }
}

/// Is there a usable device sign-in key on this phone? Real-device bug (build ab60542, 2026-12-19):
/// the key id was read from the biometry-protected item's attributes under an LAContext with
/// interactionNotAllowed — the Simulator allowed that, a real iPhone answers
/// errSecInteractionNotAllowed (-25308), so every launch logged `device-key none` and a stored key
/// was never used. The id now lives in its own plain (non-access-controlled) item; this decides
/// from the two lookups' OSStatus values (raw Int32s, so it stays testable without a Keychain).
enum DeviceKeyPresence: Equatable {
    case present(keyId: String)
    case none
    /// The protected item exists but its plain id item doesn't (what ab60542 left behind): delete
    /// the protected item now so the next sign-in re-enrols cleanly — no orphan that can never be
    /// named, revoked or reported to the page.
    case orphanDeleteProtected

    static let errSecSuccess: Int32 = 0
    static let errSecItemNotFound: Int32 = -25300
    static let errSecInteractionNotAllowed: Int32 = -25308

    /// `idStatus`/`keyId`: the plain id item lookup. `protectedStatus`: a no-prompt presence query
    /// on the protected item (success or errSecInteractionNotAllowed both mean "it exists").
    static func decide(idStatus: Int32, keyId: String?, protectedStatus: Int32) -> DeviceKeyPresence {
        let protectedExists = protectedStatus == errSecSuccess || protectedStatus == errSecInteractionNotAllowed
        if idStatus == errSecSuccess, let keyId, !keyId.isEmpty {
            // An id with no protected item behind it is just as unusable — treat as none (the
            // caller deletes the stray id item).
            return protectedExists ? .present(keyId: keyId) : .none
        }
        return protectedExists ? .orphanDeleteProtected : .none
    }
}

/// What removes the phone's own copy of the device sign-in key. Jon, 2026-12-19: signing out must
/// KEEP Face ID on this phone, like banking apps — the first build deleted the key on sign-out (and
/// the web revoked it with /auth/logout), so the next open fell back to the passkey sheet. Now only
/// things that mean "this key can never work again" or "the owner turned it off" remove it.
enum DeviceKeyEvent: Equatable {
    /// The page's `{type:'signedOutByUser'}` — an ordinary Sign out.
    case signedOutByUser
    /// The session cookie disappeared (a sign-out, seen from the cookie jar).
    case sessionCookieRemoved
    /// Profile -> Security removed a phone; `thisPhone` when it was this phone's own key.
    case removedInProfile(thisPhone: Bool)
    /// `POST /auth/device-signin` answered `device_key_invalid` (revoked by password change/reset,
    /// TOTP re-enrol, admin "revoke devices", user disabled, or removed in Profile elsewhere).
    case serverSaysInvalid
    /// Face ID turned off / no faces / no passcode: a `.biometryCurrentSet` item can't be read again.
    case biometryGone
    /// Face matched but the item couldn't be read — what a changed Face ID enrolment looks like.
    case itemUnreadable
    /// First launch after a reinstall found a key the previous install left behind.
    case reinstall

    var deletesLocalKey: Bool {
        switch self {
        case .signedOutByUser, .sessionCookieRemoved:
            return false
        case .removedInProfile(let thisPhone):
            return thisPhone
        case .serverSaysInvalid, .biometryGone, .itemUnreadable, .reinstall:
            return true
        }
    }
}

/// `POST /api/v1/auth/device-signin` answers a revoked/unknown/wrong key and a disabled user all
/// with 401 `{error:{code:'device_key_invalid'}}` (apps/api/src/routes/auth.ts) — the one answer
/// that means "delete your local copy". Anything else (offline, 429, 5xx) keeps the key.
enum DeviceSignInServerResponse {
    static func isDeviceKeyInvalid(status: Int, body: Data) -> Bool {
        guard status == 401 else { return false }
        struct Envelope: Decodable { struct Inner: Decodable { var code: String }; var error: Inner }
        return (try? JSONDecoder().decode(Envelope.self, from: body))?.error.code == "device_key_invalid"
    }
}

/// When the automatic sign-in attempt (Face ID key, or the passkey when there's no key) may run.
/// Brief: "only on cold launch or return to foreground, never immediately after the user signs
/// out". Real bug this fixes (2026-12-18 14:50:06): `login-options` fired 70ms after
/// `/auth/logout` — the app had launched signed in, so the page's own "signed out, try
/// automatically" message (posted every time the sign-in screen mounts) was never consumed until
/// Jon signed out, and then it fired straight away.
///
/// Two independent ways a sign-out is recognised, so this holds even for a web build that predates
/// the explicit message:
///   1. the page's `{type:'signedOutByUser'}`, posted before it even calls /auth/logout;
///   2. the session cookie going from present to absent while the app is running (the logout
///      response's `Max-Age=0` is the only thing that ever removes it).
struct AutoSignInGate {
    /// True on cold launch; re-armed on every return to foreground; spent by the first attempt.
    private(set) var armed = true
    private var sessionCookieSeen = false

    /// Feed every observation of the cookie jar. Returns true exactly when the session cookie has
    /// just disappeared (present -> absent) — a sign-out — which also disarms the gate.
    @discardableResult
    mutating func observeSessionCookie(present: Bool) -> Bool {
        defer { sessionCookieSeen = present }
        if sessionCookieSeen && !present {
            armed = false
            return true
        }
        return false
    }

    mutating func userSignedOut() {
        armed = false
    }

    /// The app came back to the foreground: one fresh chance, decided by the app itself (it checks
    /// /me), regardless of how the previous session ended. The cookie tracking deliberately carries
    /// on untouched — after a sign-out it's already "not seen"; while signed in it must stay "seen",
    /// or a later sign-out wouldn't be recognised.
    mutating func enteredForeground() {
        armed = true
    }

    /// The page asked for an automatic attempt (`{type:'signedOut', auto:true}`). `sessionCookiePresent`
    /// is read fresh from the cookie jar at that moment. True = go ahead (and the gate is now spent).
    mutating func takePageRequestedAttempt(sessionCookiePresent: Bool) -> Bool {
        if observeSessionCookie(present: sessionCookiePresent) { return false }
        guard armed else { return false }
        armed = false
        return true
    }

    /// The app's own foreground check. Spends the chance whether or not the person turns out to be
    /// signed out (call it BEFORE checking /me): if they're signed in, a later Sign out must not
    /// find the gate still armed. True = go ahead with the check.
    mutating func takeForegroundAttempt() -> Bool {
        guard armed else { return false }
        armed = false
        return true
    }
}

/// When to mint a device sign-in key: once per *new* session this process sees (a sign-in that
/// just happened), never for the session cookie that was already there at launch — the server
/// would refuse that one anyway (it only mints from a sign-in in the last ~10 minutes), so trying
/// would just be a wasted request on every launch.
struct DeviceKeyMintTracker {
    private var launchSessionValue: String??  // nil = not snapshotted yet; .some(nil) = no cookie at launch
    private var attempted: Set<String> = []

    mutating func snapshotAtLaunch(sessionValue: String?) {
        if launchSessionValue == nil { launchSessionValue = .some(sessionValue) }
    }

    /// True = mint now for this session (and it's recorded, so each session is tried at most once).
    mutating func shouldMint(sessionValue: String, keyAlreadyStored: Bool) -> Bool {
        guard !keyAlreadyStored, let launch = launchSessionValue else { return false }
        guard sessionValue != launch, !attempted.contains(sessionValue) else { return false }
        attempted.insert(sessionValue)
        return true
    }

    /// A transient failure (offline, server restarting) may try again on the next cookie change.
    mutating func allowRetry(sessionValue: String) {
        attempted.remove(sessionValue)
    }
}
