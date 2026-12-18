import Foundation
import UIKit
import WebKit

/// The "native 'Signed in' bridge so the Share Extension can authenticate" (brief). Needs no
/// change to apps/web at all: it watches the WKWebView's own cookie jar for the session cookie
/// the web app already sets on login (`fw_session`, per apps/api/src/auth/session.ts), and once
/// it appears, calls the same two endpoints a signed-in browser tab could call itself —
/// `GET /me` for the CSRF token, then `POST /me/app-tokens` — to mint a token for the Keychain.
/// Runs at most once per cold launch per missing-token state; a user signing out in the web view
/// does not revoke the already-minted token (that's what Profile → Security → Revoke will be for).
@MainActor
final class SignInBridge: ObservableObject {
    @Published private(set) var isMinting = false
    @Published private(set) var lastError: String?

    private let sessionCookieName = "fw_session"
    private var attempted = false

    func cookieStoreDidChange(_ cookieStore: WKHTTPCookieStore) {
        guard !attempted, KeychainStore.load() == nil else { return }
        // Set synchronously, before the async getAllCookies call below — not inside its
        // completion closure. cookiesDidChange can fire more than once in quick succession
        // (e.g. the session cookie and another cookie landing moments apart during login); since
        // this method runs on MainActor, two calls can never execute concurrently, but with the
        // flag set only inside the (async) completion, a second call arriving before the first
        // one's completion closure had run would still see `attempted == false` and mint a
        // second token. Confirmed live: production showed two /me/app-tokens mints in the same
        // second for one device.
        attempted = true
        cookieStore.getAllCookies { [weak self] cookies in
            guard let self else { return }
            guard let sessionCookie = cookies.first(where: { $0.name == self.sessionCookieName }) else {
                self.attempted = false // no session cookie yet after all — allow a retry on the next change
                return
            }
            Task { await self.mintToken(cookieHeader: "\(sessionCookie.name)=\(sessionCookie.value)") }
        }
    }

    private func mintToken(cookieHeader: String) async {
        isMinting = true
        defer { isMinting = false }
        do {
            let csrfToken = try await fetchCsrfToken(cookieHeader: cookieHeader)
            let deviceName = UIDevice.current.name
            let minted = try await APIClient.mintAppToken(sessionCookie: cookieHeader, csrfToken: csrfToken, deviceName: deviceName)
            KeychainStore.save(minted)
            lastError = nil
            NativePushNotifications.requestPermissionAfterSignIn()
        } catch {
            lastError = "\(error)"
            attempted = false // a transient failure (offline, server restarting) should retry on the next cookie change / relaunch
        }
    }

    private func fetchCsrfToken(cookieHeader: String) async throws -> String {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/me"))
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw APIError.http(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: "")
        }
        struct MeResponse: Decodable { var csrfToken: String }
        return try JSONDecoder().decode(MeResponse.self, from: data).csrfToken
    }
}
