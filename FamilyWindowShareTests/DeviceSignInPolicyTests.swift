import LocalAuthentication
import XCTest

/// The pure half of "straight to Face ID" (FamilyWindowShared/DeviceSignInPolicy.swift). The real
/// Face ID prompt and the biometry-gated Keychain read (DeviceSignIn.swift, DeviceSigninKeyStore.swift)
/// can't run headlessly in the Simulator — no automation exists for a biometric match — so this
/// covers every decision made around them instead, including the 14:50:06 "passkey attempt 70ms
/// after sign-out" bug.
final class DeviceSignInPolicyTests: XCTestCase {
    // MARK: - Face ID outcomes

    func testSuccessProceeds() {
        XCTAssertEqual(DeviceSignInFaceIDDecision.forLAErrorCode(nil), .proceed)
    }

    func testCancelLeavesThemOnTheSignInPageWithNothingOnTop() {
        for code in [LAError.Code.userCancel, .appCancel, .systemCancel, .userFallback] {
            XCTAssertEqual(DeviceSignInFaceIDDecision.forLAErrorCode(code.rawValue), .cancelled, "\(code)")
        }
    }

    func testFaceMismatchKeepsTheKeyAndDoesNotStackAPasskeySheet() {
        XCTAssertEqual(DeviceSignInFaceIDDecision.forLAErrorCode(LAError.Code.authenticationFailed.rawValue), .failedKeepKey)
    }

    func testLockoutFallsBackButKeepsTheKey() {
        XCTAssertEqual(DeviceSignInFaceIDDecision.forLAErrorCode(LAError.Code.biometryLockout.rawValue), .fallbackKeepKey)
    }

    func testFaceIDGoneDeletesTheKeyAndFallsBack() {
        for code in [LAError.Code.biometryNotEnrolled, .passcodeNotSet] {
            XCTAssertEqual(DeviceSignInFaceIDDecision.forLAErrorCode(code.rawValue), .fallbackDeleteKey, "\(code)")
        }
    }

    /// Real-device bug (2026-12-19): -6 is "Face ID switched off for this app" on a Face ID phone —
    /// keep the key and say so, never a silent passkey fall-back.
    func testBiometryNotAvailableKeepsTheKeyAndShowsTheNotice() {
        XCTAssertEqual(DeviceSignInFaceIDDecision.forLAErrorCode(LAError.Code.biometryNotAvailable.rawValue), .disabledShowNotice)
    }

    // MARK: - Asking for Face ID after a sign-in (the mint gate)

    /// Build 57e550a skipped minting on canEvaluatePolicy's -6, so iOS never asked at all.
    func testPrecheckOnlySkipsWhenThePhoneGenuinelyCannotDoFaceID() {
        XCTAssertFalse(FaceIDPrecheck.definitelyUnavailable(canEvaluateCode: nil))
        XCTAssertFalse(FaceIDPrecheck.definitelyUnavailable(canEvaluateCode: LAError.Code.biometryNotAvailable.rawValue))
        XCTAssertFalse(FaceIDPrecheck.definitelyUnavailable(canEvaluateCode: LAError.Code.biometryLockout.rawValue))
        XCTAssertTrue(FaceIDPrecheck.definitelyUnavailable(canEvaluateCode: LAError.Code.biometryNotEnrolled.rawValue))
        XCTAssertTrue(FaceIDPrecheck.definitelyUnavailable(canEvaluateCode: LAError.Code.passcodeNotSet.rawValue))
    }

    func testEnrolPromptSuccessMints() {
        var prompt = FaceIDEnrolPrompt()
        XCTAssertTrue(prompt.mayAsk)
        XCTAssertEqual(prompt.record(laErrorCode: nil), .mint)
        XCTAssertTrue(prompt.mayAsk)
    }

    func testEnrolPromptCancelIsNotAskedAgainThisLaunch() {
        var prompt = FaceIDEnrolPrompt()
        XCTAssertEqual(prompt.record(laErrorCode: LAError.Code.userCancel.rawValue), .declined)
        XCTAssertFalse(prompt.mayAsk)
        // A fresh launch starts with a fresh prompt.
        XCTAssertTrue(FaceIDEnrolPrompt().mayAsk)
    }

    func testEnrolPromptDeniedShowsTheNotice() {
        var prompt = FaceIDEnrolPrompt()
        XCTAssertEqual(prompt.record(laErrorCode: LAError.Code.biometryNotAvailable.rawValue), .declinedShowNotice)
        XCTAssertFalse(prompt.mayAsk)
    }

    // MARK: - Server response

    func testDeviceKeyInvalidIsRecognisedOnlyAsA401WithThatCode() {
        let invalid = Data(#"{"error":{"code":"device_key_invalid","message":"x"}}"#.utf8)
        XCTAssertTrue(DeviceSignInServerResponse.isDeviceKeyInvalid(status: 401, body: invalid))
        XCTAssertFalse(DeviceSignInServerResponse.isDeviceKeyInvalid(status: 429, body: invalid))
        XCTAssertFalse(DeviceSignInServerResponse.isDeviceKeyInvalid(status: 401, body: Data(#"{"error":{"code":"unauthorized"}}"#.utf8)))
        XCTAssertFalse(DeviceSignInServerResponse.isDeviceKeyInvalid(status: 401, body: Data("not json".utf8)))
    }

    // MARK: - When the automatic attempt may run

    func testColdLaunchSignedOutRunsOnce() {
        var gate = AutoSignInGate()
        gate.observeSessionCookie(present: false)
        XCTAssertTrue(gate.takePageRequestedAttempt(sessionCookiePresent: false))
        // A pull-to-refresh on the sign-in page re-mounts it — no second attempt.
        XCTAssertFalse(gate.takePageRequestedAttempt(sessionCookiePresent: false))
    }

    func testColdLaunchWithAStaleCookieStillRuns() {
        // Server-side expired session: the cookie is still in the jar, /me says 401.
        var gate = AutoSignInGate()
        gate.observeSessionCookie(present: true)
        XCTAssertTrue(gate.takePageRequestedAttempt(sessionCookiePresent: true))
    }

    /// The 14:50:06 bug: launched signed in, so the gate was never spent; Sign out then mounted
    /// the sign-in page, whose auto message fired a passkey attempt 70ms after /auth/logout.
    func testNoAttemptAfterSignOutDetectedFromTheCookieDisappearing() {
        var gate = AutoSignInGate()
        gate.observeSessionCookie(present: true) // launched signed in
        XCTAssertTrue(gate.observeSessionCookie(present: false), "present -> absent is a sign-out")
        XCTAssertFalse(gate.takePageRequestedAttempt(sessionCookiePresent: false))
    }

    func testNoAttemptEvenIfThePageMessageArrivesBeforeTheCookieObserver() {
        var gate = AutoSignInGate()
        gate.observeSessionCookie(present: true)
        // The cookie observer hasn't reported yet; the page's message reads the jar fresh.
        XCTAssertFalse(gate.takePageRequestedAttempt(sessionCookiePresent: false))
    }

    func testNoAttemptAfterAnExplicitSignOutMessage() {
        var gate = AutoSignInGate()
        gate.observeSessionCookie(present: true)
        gate.userSignedOut()
        XCTAssertFalse(gate.takePageRequestedAttempt(sessionCookiePresent: true))
    }

    func testReturnToForegroundGivesOneFreshChanceEvenAfterASignOut() {
        var gate = AutoSignInGate()
        gate.observeSessionCookie(present: true)
        gate.userSignedOut()
        gate.observeSessionCookie(present: false)
        gate.enteredForeground()
        XCTAssertTrue(gate.takeForegroundAttempt())
        XCTAssertFalse(gate.takeForegroundAttempt())
        XCTAssertFalse(gate.takePageRequestedAttempt(sessionCookiePresent: false))
    }

    /// Back from the background while still signed in (the foreground check finds /me 200), then
    /// Sign out on a web build without `signedOutByUser`: must still not fire an attempt.
    func testForegroundWhileSignedInThenSignOutStillNoAttempt() {
        var gate = AutoSignInGate()
        gate.observeSessionCookie(present: true)
        gate.enteredForeground()
        XCTAssertTrue(gate.takeForegroundAttempt()) // app checks /me: signed in, does nothing
        XCTAssertTrue(gate.observeSessionCookie(present: false))
        XCTAssertFalse(gate.takePageRequestedAttempt(sessionCookiePresent: false))
    }

    // MARK: - What removes the local key (Jon, 2026-12-19: sign-out keeps Face ID)

    func testSigningOutKeepsTheKey() {
        XCTAssertFalse(DeviceKeyEvent.signedOutByUser.deletesLocalKey)
        XCTAssertFalse(DeviceKeyEvent.sessionCookieRemoved.deletesLocalKey)
    }

    func testRemovingThisPhoneInProfileDeletesItButAnotherPhoneDoesNot() {
        XCTAssertTrue(DeviceKeyEvent.removedInProfile(thisPhone: true).deletesLocalKey)
        XCTAssertFalse(DeviceKeyEvent.removedInProfile(thisPhone: false).deletesLocalKey)
    }

    func testKeysThatCanNeverWorkAgainAreDeleted() {
        for event in [DeviceKeyEvent.serverSaysInvalid, .biometryGone, .itemUnreadable, .reinstall] {
            XCTAssertTrue(event.deletesLocalKey, "\(event)")
        }
    }

    /// Sign out (key kept), stay on the sign-in page with nothing popping up, then the next return
    /// to the app gets its one automatic attempt — which, with the key kept, is Face ID.
    func testAfterSignOutNoAttemptUntilTheNextForeground() {
        var gate = AutoSignInGate()
        gate.observeSessionCookie(present: true)
        gate.userSignedOut()
        XCTAssertFalse(DeviceKeyEvent.signedOutByUser.deletesLocalKey)
        XCTAssertTrue(gate.observeSessionCookie(present: false))
        XCTAssertFalse(gate.takePageRequestedAttempt(sessionCookiePresent: false))
        gate.enteredForeground()
        XCTAssertTrue(gate.takeForegroundAttempt())
    }

    // MARK: - Is there a key? (real-device bug: the protected item's attributes read -25308)

    func testIdItemPlusProtectedItemIsPresentEvenWhenTheProtectedItemNeedsFaceID() {
        XCTAssertEqual(DeviceKeyPresence.decide(idStatus: 0, keyId: "k1", protectedStatus: -25308), .present(keyId: "k1"))
        XCTAssertEqual(DeviceKeyPresence.decide(idStatus: 0, keyId: "k1", protectedStatus: 0), .present(keyId: "k1"))
    }

    /// Exactly what build ab60542 left on Jon's phone: a protected item, no id item.
    func testProtectedItemWithoutAnIdIsAnOrphanToDelete() {
        XCTAssertEqual(DeviceKeyPresence.decide(idStatus: -25300, keyId: nil, protectedStatus: -25308), .orphanDeleteProtected)
    }

    func testNothingStoredIsNone() {
        XCTAssertEqual(DeviceKeyPresence.decide(idStatus: -25300, keyId: nil, protectedStatus: -25300), .none)
    }

    func testStrayIdWithNoProtectedItemIsNone() {
        XCTAssertEqual(DeviceKeyPresence.decide(idStatus: 0, keyId: "k1", protectedStatus: -25300), .none)
    }

    // MARK: - When to mint

    func testMintsOnceForANewSessionButNeverForTheLaunchSession() {
        var tracker = DeviceKeyMintTracker()
        XCTAssertFalse(tracker.shouldMint(sessionValue: "new", keyAlreadyStored: false), "not before the launch snapshot")
        tracker.snapshotAtLaunch(sessionValue: "old")
        XCTAssertFalse(tracker.shouldMint(sessionValue: "old", keyAlreadyStored: false))
        XCTAssertTrue(tracker.shouldMint(sessionValue: "new", keyAlreadyStored: false))
        XCTAssertFalse(tracker.shouldMint(sessionValue: "new", keyAlreadyStored: false), "once per session")
        tracker.allowRetry(sessionValue: "new")
        XCTAssertTrue(tracker.shouldMint(sessionValue: "new", keyAlreadyStored: false), "after a transient failure")
    }

    func testNeverMintsWhenAKeyIsAlreadyStored() {
        var tracker = DeviceKeyMintTracker()
        tracker.snapshotAtLaunch(sessionValue: nil)
        XCTAssertFalse(tracker.shouldMint(sessionValue: "new", keyAlreadyStored: true))
    }

    // MARK: - Handing the session to the web view (cold-launch cookie race, 2026-12-20)

    private func cookie(_ value: String, secure: Bool = true) -> HTTPCookie {
        var props: [HTTPCookiePropertyKey: Any] = [.name: "fw_session", .value: value, .domain: "family.tuppernet.co.uk", .path: "/"]
        if secure { props[.secure] = "TRUE" }
        return HTTPCookie(properties: props)!
    }

    func testSessionCookieKeepsTheServersAttributes() {
        let url = URL(string: "https://family.tuppernet.co.uk/api/v1/auth/device-signin")!
        let headers = ["Set-Cookie": "fw_session=abc123; Path=/; HttpOnly; SameSite=Lax; Max-Age=7776000; Secure"]
        let parsed = SessionCookieHandoff.sessionCookie(fromResponseHeaders: headers, url: url)
        XCTAssertEqual(parsed?.value, "abc123")
        XCTAssertEqual(parsed?.path, "/")
        XCTAssertEqual(parsed?.domain, "family.tuppernet.co.uk")
        XCTAssertEqual(parsed?.isSecure, true)
        XCTAssertEqual(parsed?.isHTTPOnly, true)
        XCTAssertNotNil(parsed?.expiresDate, "Max-Age must survive — a bare name=value would make it a session cookie")
    }

    func testCheckFindsTheNewCookieAndFlagsStaleOnes() {
        let (ok, okStale) = SessionCookieHandoff.check(storeCookies: [cookie("new")], expectedValue: "new")
        XCTAssertEqual(ok, .init(present: true, staleCount: 0))
        XCTAssertTrue(okStale.isEmpty)

        let (mixed, stale) = SessionCookieHandoff.check(storeCookies: [cookie("old"), cookie("new")], expectedValue: "new")
        XCTAssertEqual(mixed, .init(present: true, staleCount: 1))
        XCTAssertEqual(stale.map(\.value), ["old"])

        let (missing, _) = SessionCookieHandoff.check(storeCookies: [cookie("old")], expectedValue: "new")
        XCTAssertFalse(missing.present)
    }

    func testRetryOnlyOnceAndOnlyJustAfterASignIn() {
        var retry = SignInCookieRetry()
        let t0 = Date()
        XCTAssertFalse(retry.shouldRetry(unauthorizedAt: t0), "no sign-in yet")
        retry.recordSignInReload(at: t0)
        XCTAssertTrue(retry.shouldRetry(unauthorizedAt: t0.addingTimeInterval(1)))
        XCTAssertFalse(retry.shouldRetry(unauthorizedAt: t0.addingTimeInterval(1.5)), "once per sign-in")

        retry.recordSignInReload(at: t0)
        XCTAssertFalse(retry.shouldRetry(unauthorizedAt: t0.addingTimeInterval(SignInCookieRetry.windowSeconds + 1)), "too late")
    }

    // MARK: - The "Sign in with Face ID next time?" offer

    private func offer(
        fromFaceID: Bool = false, keyStored: Bool = false, canEvaluate: Int? = nil,
        shown: Bool = false, notice: Bool = false, snoozedUntil: Date? = nil, now: Date = Date()
    ) -> FaceIDOfferPolicy.Decision {
        FaceIDOfferPolicy.decide(
            sessionFromFaceID: fromFaceID, keyStored: keyStored, canEvaluateCode: canEvaluate,
            shownThisLaunch: shown, noticeVisible: notice, snoozedUntil: snoozedUntil, now: now
        )
    }

    func testOffersAfterAFreshSignInWithNoKey() {
        XCTAssertEqual(offer(), .offer)
        // -6 before the app has ever asked is exactly when the offer must still appear.
        XCTAssertEqual(offer(canEvaluate: LAError.Code.biometryNotAvailable.rawValue), .offer)
    }

    func testNeverOnAFaceIDSignInOrWithAKeyStored() {
        XCTAssertEqual(offer(fromFaceID: true), .suppress(reason: "faceid-signin"))
        XCTAssertEqual(offer(keyStored: true), .suppress(reason: "key-present"))
    }

    func testNotOnAPhoneWithoutFaceID() {
        XCTAssertEqual(offer(canEvaluate: LAError.Code.biometryNotEnrolled.rawValue), .suppress(reason: "no-faceid LAError=-7"))
        XCTAssertEqual(offer(canEvaluate: LAError.Code.passcodeNotSet.rawValue), .suppress(reason: "no-faceid LAError=-5"))
    }

    func testOnceALaunchAndNeverOverTheNotice() {
        XCTAssertEqual(offer(shown: true), .suppress(reason: "shown-this-launch"))
        XCTAssertEqual(offer(notice: true), .suppress(reason: "notice-visible"))
    }

    func testNotNowSnoozesForThirtyDays() {
        let now = Date()
        let until = FaceIDOfferPolicy.snoozeUntil(from: now)
        XCTAssertEqual(until.timeIntervalSince(now), 30 * 24 * 60 * 60, accuracy: 1)
        XCTAssertEqual(offer(snoozedUntil: until, now: now.addingTimeInterval(29 * 24 * 60 * 60)), .suppress(reason: "snoozed"))
        XCTAssertEqual(offer(snoozedUntil: until, now: now.addingTimeInterval(31 * 24 * 60 * 60)), .offer)
    }
}
