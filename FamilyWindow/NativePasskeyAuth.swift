import AuthenticationServices
import Foundation
import OSLog
import UIKit

/// Runs the passkey sign-in ceremony natively (brief: "inside WKWebView, navigator.credentials
/// .get() needs a user gesture and shows the generic chooser... do the passkey sign-in NATIVELY
/// in the container app"). One instance per attempt — never reused across ceremonies, since
/// ASAuthorizationController's delegate callbacks are one-shot.
@MainActor
final class NativePasskeyAuth: NSObject {
    enum Outcome {
        /// A real session cookie, ready to hand to the WKWebView's cookie store.
        case signedIn(cookieHeader: String)
        /// Didn't sign in. `code` is NativePasskeyErrorReporting's classification
        /// (`no_credential`, `not_associated`, `unknown_credential`, `failed`) — what the page
        /// uses to choose friendly words (or, for the automatic attempt, to say nothing at all);
        /// `reason` is the exact NSError detail, for os_log and the launch diagnostics only.
        case failed(code: String, reason: String)
    }

    private static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "native-passkey")

    private var continuation: CheckedContinuation<ASAuthorization, Error>?
    private weak var anchorWindow: UIWindow?
    /// Held for the whole ceremony: nothing else retains an ASAuthorizationController once
    /// performRequests() returns, and a released controller never calls its delegate back.
    private var controller: ASAuthorizationController?

    /// Always a discoverable ("usernameless") request — no `allowCredentials` narrowing any more.
    /// ROOT CAUSE of "You don't have any passwords or passkeys saved for this app" (production
    /// log, 2026-12-18): at 11:03:31 a native sign-in succeeded (login-options -> passkey/login
    /// 200 -> page reload, which only the native flow does) and this class remembered that
    /// credential id in the Keychain. Jon then deleted that passkey in Profile -> Security and
    /// registered a new one — iCloud Keychain replaces a passkey with the same RP + user handle,
    /// so the old credential no longer exists on the phone. Every later attempt, automatic AND
    /// the explicit button, sent the dead id as `credentialIdHint`, the server narrowed
    /// `allowCredentials` to it, and iOS correctly found nothing matching — while the real
    /// passkey sat in the same keychain. The remembered id also survives deleting the app
    /// (Keychain items do), so reinstalling never cleared it.
    func run(auto: Bool, anchorWindow: UIWindow) async -> Outcome {
        self.anchorWindow = anchorWindow
        LaunchPhaseLog.mark("passkey-signin-start", auto ? "auto" : "manual")
        do {
            let optionsResponse = try await fetchLoginOptions()
            guard let challenge = Base64URL.decode(optionsResponse.options.challenge) else {
                throw NativePasskeyError.message("server challenge wasn't valid base64url")
            }
            let authorization = try await performCeremony(challenge: challenge, auto: auto)
            guard let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion else {
                throw NativePasskeyError.message("unexpected credential type from ASAuthorizationController")
            }
            let response = PasskeyAssertionBuilder.build(
                credentialID: credential.credentialID,
                clientDataJSON: credential.rawClientDataJSON,
                authenticatorData: credential.rawAuthenticatorData,
                signature: credential.signature,
                userHandle: credential.userID
            )
            let cookieHeader = try await submitLogin(flowId: optionsResponse.flowId, response: response)
            LaunchPhaseLog.mark("passkey-signin-ok")
            return .signedIn(cookieHeader: cookieHeader)
        } catch {
            let detail = NativePasskeyErrorReporting.describe(error)
            let code = NativePasskeyErrorReporting.code(for: error)
            Self.log.error("ceremony failed (auto=\(auto, privacy: .public), code=\(code, privacy: .public)): \(detail, privacy: .public)")
            LaunchPhaseLog.mark("passkey-signin-failed", "auto=\(auto) code=\(code) \(detail)")
            return .failed(code: code, reason: detail)
        }
    }

    private func fetchLoginOptions() async throws -> PasskeyLoginOptionsResponse {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/auth/passkey/login-options"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The server's checkOrigin middleware only rejects a *present, mismatched* Origin — a
        // native URLSession request sends none by default, but setting the real production
        // origin explicitly (brief's own instruction) is unambiguous either way, and is also
        // what the resulting clientDataJSON's own `origin` field needs to be for the server's
        // expectedOrigin check in /passkey/login to pass (see that route's own handling below).
        request.setValue(AppConfig.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONEncoder().encode([String: String]())

        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.throwIfNotOK(response, data: data)
        return try JSONDecoder().decode(PasskeyLoginOptionsResponse.self, from: data)
    }

    private func performCeremony(challenge: Data, auto: Bool) async throws -> ASAuthorization {
        // The platform provider is not "iCloud Keychain only": on iOS 17+ the same request is
        // also answered by any enabled third-party passkey provider (Settings -> General ->
        // AutoFill & Passwords) whose passkeys are registered for this RP — that is what the
        // sheet's "More from Authenticator…" row is. No allowedCredentials (see run()).
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: AppConfig.baseURL.host ?? "family.tuppernet.co.uk")
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        request.userVerificationPreference = .required

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller

        defer { self.controller = nil }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            if auto {
                // Straight to Face ID when a passkey for this app is on the phone; when there is
                // none, iOS returns .canceled immediately WITHOUT showing any sheet — the silent
                // skip the automatic attempt needs (reported to the page as no_credential, which
                // it never displays).
                controller.performRequests(options: .preferImmediatelyAvailableCredentials)
            } else {
                controller.performRequests()
            }
        }
    }

    private func submitLogin(flowId: String, response: AuthenticationResponseJSON) async throws -> String {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/auth/passkey/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(AppConfig.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONEncoder().encode([
            "flowId": AnyEncodable(flowId),
            "response": AnyEncodable(response),
        ])

        let (data, httpResponse) = try await URLSession.shared.data(for: request)
        try Self.throwIfNotOK(httpResponse, data: data)
        guard let http = httpResponse as? HTTPURLResponse,
              let url = http.url,
              let setCookieFields = http.allHeaderFields as? [String: String]
        else {
            throw NativePasskeyError.message("no response headers on passkey/login")
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: setCookieFields, for: url)
        guard let sessionCookie = cookies.first(where: { $0.name == "fw_session" }) else {
            throw NativePasskeyError.message("passkey/login succeeded but no fw_session cookie came back")
        }
        return "\(sessionCookie.name)=\(sessionCookie.value)"
    }

    private static func throwIfNotOK(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw NativePasskeyError.message("invalid response") }
        guard (200 ..< 300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw NativePasskeyError.message("HTTP \(http.statusCode): \(body)")
        }
    }
}

extension NativePasskeyAuth: ASAuthorizationControllerDelegate {
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        continuation?.resume(returning: authorization)
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

extension NativePasskeyAuth: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        anchorWindow ?? UIWindow()
    }
}

/// `JSONEncoder` needs a single concrete `Encodable` type for a heterogeneous dictionary
/// (`flowId: String`, `response: AuthenticationResponseJSON`) — this just forwards `encode(to:)`
/// to whichever concrete value it wraps.
struct AnyEncodable: Encodable {
    private let encodeClosure: (Encoder) throws -> Void

    init<T: Encodable>(_ wrapped: T) {
        encodeClosure = { encoder in try wrapped.encode(to: encoder) }
    }

    func encode(to encoder: Encoder) throws {
        try encodeClosure(encoder)
    }
}
