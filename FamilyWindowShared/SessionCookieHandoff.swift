import Foundation

/// Handing a natively-obtained session to the WKWebView (device sign-in key or native passkey —
/// WebContainerView.Coordinator.applySessionCookie). Real-device bug (5a03690, 2026-12-20 09:27):
/// `/auth/device-signin` returned 200 ~1.1s after a cold launch, the cookie was set and the page
/// reloaded — and the page's next two `/me` were 401, so Jon had to scan Face ID a second time.
/// Two things were wrong: the reload didn't wait for the cookie to be visibly in the store, and
/// the cookie was rebuilt from a bare "fw_session=<value>" (dropping the server's Secure,
/// HttpOnly and Max-Age), so it could fail to replace a stale Secure `fw_session` already in the
/// jar. Kept pure (no WebKit) so FamilyWindowShareTests can check it.
enum SessionCookieHandoff {
    static let cookieName = "fw_session"

    struct Check: Equatable {
        /// The new cookie is in the store with exactly the server's value.
        var present: Bool
        /// Any other `fw_session` cookie (a stale session) — deleted before reloading, so the
        /// page's first `/me` can only ever send the new one.
        var staleCount: Int
    }

    /// `stale` comes back as the actual cookies to delete.
    static func check(storeCookies: [HTTPCookie], expectedValue: String) -> (check: Check, stale: [HTTPCookie]) {
        let named = storeCookies.filter { $0.name == cookieName }
        let stale = named.filter { $0.value != expectedValue }
        let present = named.contains { $0.value == expectedValue }
        return (Check(present: present, staleCount: stale.count), stale)
    }

    /// The `fw_session` cookie exactly as the server set it — built from the response's own
    /// Set-Cookie header(s) for the response URL, so domain (host-only), path, Secure, HttpOnly
    /// and expiry all match what a normal browser sign-in would have stored.
    static func sessionCookie(fromResponseHeaders headers: [String: String], url: URL) -> HTTPCookie? {
        HTTPCookie.cookies(withResponseHeaderFields: headers, for: url).first { $0.name == cookieName }
    }

    /// Up to this many set-then-verify rounds, ~150ms apart (about 1s in all) before reloading anyway.
    static let maxAttempts = 6
    static let attemptDelayNanoseconds: UInt64 = 150_000_000
}

/// The safety net: the page says `me-failed unauthorized` within a few seconds of a reload that
/// followed a native sign-in -> put the cookie back and reload once more, with no new Face ID.
/// Once per sign-in.
struct SignInCookieRetry {
    static let windowSeconds: TimeInterval = 5

    private var signedInAt: Date?
    private var used = false

    mutating func recordSignInReload(at date: Date) {
        signedInAt = date
        used = false
    }

    mutating func shouldRetry(unauthorizedAt date: Date) -> Bool {
        guard let signedInAt, !used else { return false }
        let elapsed = date.timeIntervalSince(signedInAt)
        guard elapsed >= 0, elapsed <= Self.windowSeconds else { return false }
        used = true
        return true
    }
}
