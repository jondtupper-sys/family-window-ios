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
        /// The auto (`.preferImmediatelyAvailableCredentials`) case failing — no local passkey,
        /// cancelled, or a network hiccup. Never shown as an error; the web form appears instead.
        case notAttempted(reason: String)
        /// The explicit (button-tap) case failing — still reported back to the page (which
        /// falls back to its own form via `window.FamilyWindowNativeResult`), but worth a
        /// visible `os_log` line since a person actually asked for this.
        case failed(reason: String)
    }

    private static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "native-passkey")

    private var continuation: CheckedContinuation<ASAuthorization, Error>?
    private weak var anchorWindow: UIWindow?

    /// `credentialIdHint`: the native side's own remembered credential id (`KeychainStore`),
    /// narrowing the platform's chooser the same way the web app's own
    /// `attemptDirectAutoFaceId` does server-side — set once a ceremony has succeeded here
    /// before, nil on the very first native attempt (falls back to discoverable/usernameless,
    /// which still works, just without the chooser-skipping optimisation).
    func run(auto: Bool, credentialIdHint: String?, anchorWindow: UIWindow) async -> Outcome {
        self.anchorWindow = anchorWindow
        do {
            let optionsResponse = try await fetchLoginOptions(credentialIdHint: credentialIdHint)
            guard let challenge = Base64URL.decode(optionsResponse.options.challenge) else {
                throw NativePasskeyError.message("server challenge wasn't valid base64url")
            }
            let authorization = try await performCeremony(
                challenge: challenge,
                allowedCredentialIDs: (optionsResponse.options.allowCredentials ?? []).compactMap { Base64URL.decode($0.id) },
                auto: auto
            )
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
            KeychainStore.saveRememberedPasskeyCredentialId(response.id)
            return .signedIn(cookieHeader: cookieHeader)
        } catch let error as ASAuthorizationError where error.code == .canceled {
            let detail = NativePasskeyErrorReporting.describe(error)
            Self.log.error("ceremony cancelled (auto=\(auto, privacy: .public)): \(detail, privacy: .public)")
            // The auto path's reason is deliberately left as the bare word "cancelled" — brief:
            // "Never shown as an error", the page just falls back to its form silently. The
            // button-tap path gets the full domain/code detail instead of just "cancelled": a
            // real report showed the system sheet reading "You don't have any passwords or
            // passkeys saved for this app" (no matching iCloud Keychain credential) end in this
            // exact .canceled branch, indistinguishable from an actual user cancellation unless
            // the detail comes along too.
            return auto ? .notAttempted(reason: "cancelled") : .failed(reason: "cancelled: \(detail)")
        } catch {
            let detail = NativePasskeyErrorReporting.describe(error)
            Self.log.error("ceremony failed (auto=\(auto, privacy: .public)): \(detail, privacy: .public)")
            return auto ? .notAttempted(reason: detail) : .failed(reason: detail)
        }
    }

    private func fetchLoginOptions(credentialIdHint: String?) async throws -> PasskeyLoginOptionsResponse {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/auth/passkey/login-options"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The server's checkOrigin middleware only rejects a *present, mismatched* Origin — a
        // native URLSession request sends none by default, but setting the real production
        // origin explicitly (brief's own instruction) is unambiguous either way, and is also
        // what the resulting clientDataJSON's own `origin` field needs to be for the server's
        // expectedOrigin check in /passkey/login to pass (see that route's own handling below).
        request.setValue(AppConfig.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        var body: [String: String] = [:]
        if let credentialIdHint { body["credentialIdHint"] = credentialIdHint }
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.throwIfNotOK(response, data: data)
        return try JSONDecoder().decode(PasskeyLoginOptionsResponse.self, from: data)
    }

    private func performCeremony(challenge: Data, allowedCredentialIDs: [Data], auto: Bool) async throws -> ASAuthorization {
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: AppConfig.baseURL.host ?? "family.tuppernet.co.uk")
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        if !allowedCredentialIDs.isEmpty {
            request.allowedCredentials = allowedCredentialIDs.map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
        }

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self

        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            if auto {
                // Goes straight to Face ID with no chooser; fails (silently, to the caller) if
                // there's no immediately-available local passkey. Brief's own wording.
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

enum NativePasskeyError: Error {
    case message(String)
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
