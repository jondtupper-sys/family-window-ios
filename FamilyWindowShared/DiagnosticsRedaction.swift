import Foundation

/// Last line of defence for the launch diagnostics upload (LaunchPhaseLog -> POST
/// /api/v1/app-diagnostics): every phase name and detail goes through this before it's kept.
/// The app never puts a secret in a mark on purpose (the device sign-in key, session cookie and
/// CSRF token are never logged), but some details are text the app doesn't control — a page's
/// console.error, an NSError description, a server error body — and those could one day carry an
/// invite/reset link (`?token=`) or a header. Anything shaped like a credential is replaced.
enum DiagnosticsRedaction {
    private static let rules: [(NSRegularExpression, String)] = [
        // Query/form values for anything token-, key- or secret-like: ?token=…, &resetToken=…, key=…
        // (not `code=`: the app's own marks use it for error codes, e.g. code=device_key_invalid).
        (try! NSRegularExpression(pattern: #"(?i)\b((?:reset)?token|key|secret|password|csrf(?:token)?)=([^&\s"']+)"#), "$1=[redacted]"),
        // Cookies and auth headers.
        (try! NSRegularExpression(pattern: #"(?i)\b(fw_session|fw_trusted_device)=([^;\s"']+)"#), "$1=[redacted]"),
        (try! NSRegularExpression(pattern: #"(?i)\b(bearer)\s+[A-Za-z0-9._~+/=-]+"#), "$1 [redacted]"),
        // JSON fields: "key":"…", "token":"…", "csrfToken":"…", "password":"…".
        (try! NSRegularExpression(pattern: #"(?i)"(key|token|csrfToken|password|secret)"\s*:\s*"[^"]*""#), "\"$1\":\"[redacted]\""),
        // Any long hex run — every secret this app handles (session, CSRF, device key, app token) is 64 hex chars.
        (try! NSRegularExpression(pattern: #"\b[0-9a-fA-F]{32,}\b"#), "[hex]"),
    ]

    static func scrub(_ text: String) -> String {
        var out = text
        for (regex, template) in rules {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        return out
    }
}
