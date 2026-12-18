import WebKit

/// The web<->native contract (brief, matched exactly with worker 504's web-side change):
///   - `window.FamilyWindowNative = { version: 1, passkey: true, passkeyRegister: true }`,
///     injected at document start — `passkey` tells the SignIn screen not to call
///     `navigator.credentials` itself; `passkeyRegister` tells Profile -> Security's
///     "Use Face ID to sign in" button the same, for registration.
///   - **Sign-in**: the page posts `{type:'signedOut', auto:true}` on mount (if the
///     remembered-passkey flag is on) or `{type:'requestPasskeySignIn'}` (Face ID button) to
///     `window.webkit.messageHandlers.fwNative`. Native calls
///     `window.FamilyWindowNativeResult({ok:false, reason})` on cancel/failure, so the page falls
///     back to its own form. On success, native just sets the session cookie and reloads — see
///     WebContainerView.Coordinator.applySessionCookie.
///   - **Registration** (brief, after a real device report that web-side registration can land a
///     passkey somewhere native assertion can't see — see README): the page posts
///     `{type:'registerPasskey', csrfToken:'<string>'}` (Profile -> Security's button) — the CSRF
///     token the page already holds (`getCsrfToken()` in apps/web/src/lib/api.ts), since native
///     has no API-token session of its own at this point, only the WKWebView's session cookie.
///     Native calls back `window.FamilyWindowNativeRegisterResult({ok:true})` or
///     `{ok:false, reason})` — a SEPARATE callback from FamilyWindowNativeResult, since that one
///     is wired to SignIn.tsx's 20s-timeout state machine, not Profile -> Security's.
enum NativePasskeyBridge {
    static let bridgeScript: WKUserScript = {
        // The confirmation line reuses the existing fwDiagnostics handler (not a new concept) —
        // cheap, permanent evidence in os_log that the bridge actually loaded, both for this
        // worker's own verification and for anyone debugging a real report later.
        let source = """
        window.FamilyWindowNative = { version: 1, passkey: true, passkeyRegister: true };
        try { window.webkit.messageHandlers.fwDiagnostics.postMessage({ kind: 'native-bridge-loaded', detail: 'FamilyWindowNative installed' }); } catch (e) {}
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }()
}
