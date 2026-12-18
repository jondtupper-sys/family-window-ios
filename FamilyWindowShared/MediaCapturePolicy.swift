import Foundation

/// Who may use the microphone inside the app's WKWebView ("Record a voice message").
///
/// Pure on purpose — plain strings and Ints, no WebKit types — so it's unit-tested in
/// FamilyWindowShareTests without a web view. WebContainerView's WKUIDelegate hands it the
/// requesting frame's origin and turns the answer into `.grant` / `.deny`.
///
/// Granted only when all of these hold:
/// - it's the microphone alone (never the camera, never camera+mic),
/// - it's the page's main frame (never an embedded iframe),
/// - the origin is exactly the app's own site: same scheme, host and port as `AppConfig.baseURL`.
///
/// Everything else is denied outright rather than falling back to WebKit's own prompt, so a
/// page the app navigated to by accident can never ask for the mic at all.
enum MediaCapturePolicy {
    static func shouldGrant(
        originProtocol: String,
        originHost: String,
        originPort: Int,
        isMicrophoneOnly: Bool,
        isMainFrame: Bool,
        appBaseURL: URL
    ) -> Bool {
        guard isMicrophoneOnly, isMainFrame else { return false }
        guard let scheme = appBaseURL.scheme?.lowercased(), let host = appBaseURL.host?.lowercased() else { return false }
        guard originProtocol.lowercased() == scheme, originHost.lowercased() == host else { return false }
        return effectivePort(originPort == 0 ? nil : originPort, scheme: scheme) == effectivePort(appBaseURL.port, scheme: scheme)
    }

    /// WKSecurityOrigin reports 0 for "the scheme's default port"; a URL reports nil. Both mean 443/80.
    private static func effectivePort(_ port: Int?, scheme: String) -> Int {
        if let port { return port }
        return scheme == "https" ? 443 : 80
    }
}
