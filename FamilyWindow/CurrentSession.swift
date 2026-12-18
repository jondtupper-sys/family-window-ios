import Foundation
import WebKit

/// Reads the live `fw_session` cookie directly from the WKWebView's own cookie store, then
/// fetches a fresh CSRF token for it via `GET /me` — the same two steps `SignInBridge` already
/// does right after a sign-in, factored out here so `NativePushNotifications` can reuse them
/// independently of when (relative to sign-in) a device token actually arrives.
@MainActor
enum CurrentSession {
    static func current() async -> (cookieHeader: String, csrfToken: String)? {
        let cookies = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        guard let sessionCookie = cookies.first(where: { $0.name == "fw_session" }) else { return nil }
        let cookieHeader = "\(sessionCookie.name)=\(sessionCookie.value)"
        guard let csrfToken = try? await fetchCsrfToken(cookieHeader: cookieHeader) else { return nil }
        return (cookieHeader, csrfToken)
    }

    private static func fetchCsrfToken(cookieHeader: String) async throws -> String {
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
