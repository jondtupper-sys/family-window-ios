import WebKit

/// The web<->native contract (brief, matched exactly with worker 504's web-side change) —
/// `window.FamilyWindowNative` is the one shared flag object, extended with each new native-only
/// capability rather than growing a separate injected object per feature:
///   - `window.FamilyWindowNative = { version: 1, passkey: true, passkeyRegister: true,
///     picker: true }`, injected at document start — `passkey` tells the SignIn screen not to
///     call `navigator.credentials` itself; `passkeyRegister` tells Profile -> Security's
///     "Use Face ID to sign in" button the same, for registration; `picker` is the native photo
///     picker (NativePhotoPicker.swift).
///   - **Sign-in**: the page posts `{type:'signedOut', auto:true}` on mount (if the
///     remembered-passkey flag is on) or `{type:'requestPasskeySignIn'}` (Face ID button) to
///     `window.webkit.messageHandlers.fwNative`. Native calls
///     `window.FamilyWindowNativeResult({ok:false, auto, code, reason?, detail})` on
///     cancel/failure, so the page falls back to its own form: `code` is `no_credential` |
///     `not_associated` | `unknown_credential` | `failed`; `reason` is display-safe plain words and
///     is omitted for the automatic attempt (which must show nothing); `detail` is the raw NSError,
///     diagnostics only. Always a discoverable request — no remembered-credential narrowing. On success, native just sets the session cookie and reloads — see
///     WebContainerView.Coordinator.applySessionCookie.
///   - **Registration** (brief, after a real device report that web-side registration can land a
///     passkey somewhere native assertion can't see — see README): the page posts
///     `{type:'registerPasskey', csrfToken:'<string>'}` (Profile -> Security's button) — the CSRF
///     token the page already holds (`getCsrfToken()` in apps/web/src/lib/api.ts), since native
///     has no API-token session of its own at this point, only the WKWebView's session cookie.
///     Native calls back `window.FamilyWindowNativeRegisterResult({ok:true, credentialId})` or
///     `{ok:false, code, detail})` (`code` adds `already_registered`) — a SEPARATE callback from FamilyWindowNativeResult, since that one
///     is wired to SignIn.tsx's 20s-timeout state machine, not Profile -> Security's.
///   - **Photo picker**: the page posts `{type:'pickPhotos', max:N, append:bool}` (max clamped
///     to 1...20). Native presents PHPickerViewController (ordered selection) and calls back
///     `window.FamilyWindowNativePicked({type:'pickedPhotos', items:[...], cancelled:bool,
///     failed:N})` (NativePhotoPicker.swift / WebContainerView.Coordinator.runPhotoPicker). Each
///     item is `{url, name, mime, size, isVideo, takenAt?, lat?, lon?}`, in selection order, where
///     `url` is a `fwnative://picked/<id>` URL the page can `fetch()` (needs `fwnative:` in the
///     CSP's connect-src) and `takenAt` (when present) is day-precision —
///     `{precision:'day', year, month, day}`, matching the web's own EventDate shape. `append:false`
///     frees the previous pick's files; `append:true` keeps them reachable.
///   - **Straight to Face ID** (DeviceSignIn.swift): `deviceSignIn: true` plus
///     `deviceSignInKeyId: '<id>' | null` — the id (never the secret) of the device sign-in key this
///     phone holds, kept current live by WebContainerView.Coordinator.refreshDeviceSignInBridge.
///     The page posts `{type:'signedOutByUser'}` on an explicit Sign out, BEFORE calling
///     /auth/logout: native skips the automatic attempt on the sign-in page that follows, and KEEPS
///     the key (Jon, 2026-12-19, "like banking apps") so the next open goes straight to Face ID.
///     Profile -> Security posts `{type:'deviceSignInKeyRemoved', keyId}` after removing this phone's
///     key, which does delete it. `{type:'signedOut', auto:true}` and `{type:'requestPasskeySignIn'}`
///     (the Face ID button) both try the device key first (Face ID only), then the passkey; results
///     come back on the same `FamilyWindowNativeResult` callback. `faceIdEnrol: true`: Profile ->
///     Security may post `{type:'enableFaceIDSignIn'}` ("Turn on Face ID for this iPhone"); native
///     answers `window.FamilyWindowNativeFaceIDResult({ok, code})`, code `cancelled` | `denied` |
///     `reauth_required` | `unavailable` | `failed`. The app also offers this by itself right
///     after a sign-in (FaceIDOfferSheet).
///   - **Push**: the page can optionally post `{type:'enableNotifications'}` to trigger the same
///     permission prompt native already shows automatically right after a successful sign-in
///     (NativePushNotifications.swift) — no callback message, iOS's own system sheet is the UI.
///     `apnsToken` (hex or null) is this phone's push token: Sign out sends it with /auth/logout
///     so the server stops this person's notifications on this phone.
///     A tapped notification calls `window.FamilyWindowNativeOpenItem({itemId})` once the page
///     has rendered; if the page doesn't define it, native loads `/?item=<itemId>` instead.
enum NativePasskeyBridge {
    /// Rebuilt whenever the device sign-in key changes (a user script is fixed once added, so the
    /// Coordinator swaps it — see refreshDeviceSignInBridge — for the next page load).
    static func bridgeScript(deviceSignInKeyId: String?, apnsToken: String? = nil) -> WKUserScript {
        // The confirmation line reuses the existing fwDiagnostics handler (not a new concept) —
        // cheap, permanent evidence in os_log that the bridge actually loaded, both for this
        // worker's own verification and for anyone debugging a real report later.
        let source = """
        window.FamilyWindowNative = { version: 1, passkey: true, passkeyRegister: true, picker: true, deviceSignIn: true, faceIdEnrol: true, deviceSignInKeyId: \(jsLiteral(deviceSignInKeyId)), apnsToken: \(jsLiteral(apnsToken)) };
        try { window.webkit.messageHandlers.fwDiagnostics.postMessage({ kind: 'native-bridge-loaded', detail: 'FamilyWindowNative installed' }); } catch (e) {}
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    /// Updates the already-loaded page in place (no reload) — e.g. a key minted right after a
    /// password sign-in, which never reloads the page.
    static func liveKeyIdUpdate(deviceSignInKeyId: String?, apnsToken: String? = nil) -> String {
        "if (window.FamilyWindowNative) { window.FamilyWindowNative.deviceSignInKeyId = \(jsLiteral(deviceSignInKeyId)); window.FamilyWindowNative.apnsToken = \(jsLiteral(apnsToken)); }"
    }

    /// A JSON-encoded string (or `null`) — never string interpolation of raw text into JS.
    private static func jsLiteral(_ value: String?) -> String {
        guard let value, let data = try? JSONSerialization.data(withJSONObject: [value]),
              let array = String(data: data, encoding: .utf8)
        else { return "null" }
        return String(array.dropFirst().dropLast())
    }
}
