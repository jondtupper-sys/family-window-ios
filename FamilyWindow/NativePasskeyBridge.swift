import WebKit

/// The web<->native contract (brief, matched exactly with worker 504's web-side change):
///   - `window.FamilyWindowNative = { version: 1, passkey: true }`, injected at document start,
///     tells the SignIn screen not to call `navigator.credentials` itself.
///   - The page posts `{type:'signedOut', auto:true}` on mount (if the remembered-passkey flag
///     is on) or `{type:'requestPasskeySignIn'}` (the user tapped the Face ID button) to
///     `window.webkit.messageHandlers.fwNative`.
///   - Native calls `window.FamilyWindowNativeResult({ok:false, reason})` on cancel/failure, so
///     the page falls back to its own form. On success, native just sets the session cookie and
///     reloads — see WebContainerView.Coordinator.applySessionCookie.
enum NativePasskeyBridge {
    static let bridgeScript: WKUserScript = {
        // The confirmation line reuses the existing fwDiagnostics handler (not a new concept) —
        // cheap, permanent evidence in os_log that the bridge actually loaded, both for this
        // worker's own verification and for anyone debugging a real report later.
        let source = """
        window.FamilyWindowNative = { version: 1, passkey: true };
        try { window.webkit.messageHandlers.fwDiagnostics.postMessage({ kind: 'native-bridge-loaded', detail: 'FamilyWindowNative installed' }); } catch (e) {}
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }()
}
