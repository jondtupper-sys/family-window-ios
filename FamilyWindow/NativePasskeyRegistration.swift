import AuthenticationServices
import Foundation
import OSLog
import UIKit

/// Runs passkey *registration* natively (brief, after a real device report — see README's "Face
/// ID sign-in fails" section): the web's own `startRegistration()` (navigator.credentials.create,
/// inside the WKWebView) can get fulfilled by whichever passkey/AutoFill provider the device
/// currently has as its default — e.g. a third-party password manager — not necessarily iCloud
/// Keychain. `ASAuthorizationPlatformPublicKeyCredentialProvider` only ever talks to iCloud
/// Keychain, so creating the credential through it (instead of through the web) guarantees the
/// same store the native *assertion* side (NativePasskeyAuth.swift) reads from — no more
/// "You don't have any passwords or passkeys saved for this app" for a passkey that really does
/// exist, just not where native assertion looks.
@MainActor
final class NativePasskeyRegistration: NSObject {
    enum Outcome {
        case registered(credentialId: String)
        /// `code`: NativePasskeyErrorReporting.code(for:) — e.g. `already_registered` when iOS
        /// refuses a duplicate because this phone already holds one of the account's passkeys.
        case failed(code: String, reason: String)
    }

    private static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "native-passkey-register")

    private var continuation: CheckedContinuation<ASAuthorization, Error>?
    private weak var anchorWindow: UIWindow?
    /// Held for the whole ceremony — see NativePasskeyAuth.controller.
    private var controller: ASAuthorizationController?

    func run(cookieHeader: String, csrfToken: String, deviceName: String, anchorWindow: UIWindow) async -> Outcome {
        self.anchorWindow = anchorWindow
        LaunchPhaseLog.mark("passkey-register-start")
        do {
            let optionsResponse = try await fetchRegisterOptions(cookieHeader: cookieHeader, csrfToken: csrfToken)
            let options = optionsResponse.options
            guard let challenge = Base64URL.decode(options.challenge), let userID = Base64URL.decode(options.user.id) else {
                throw NativePasskeyError.message("server register-options response wasn't valid base64url")
            }
            let authorization = try await performCeremony(
                challenge: challenge,
                name: options.user.name,
                userID: userID,
                excludedCredentialIDs: (options.excludeCredentials ?? []).compactMap { Base64URL.decode($0.id) }
            )
            guard let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration else {
                throw NativePasskeyError.message("unexpected credential type from ASAuthorizationController")
            }
            // `rawAttestationObject` is `Data?` — nil only if the platform authenticator somehow
            // couldn't produce one at all, which isn't a real-world case for a Secure
            // Enclave-backed platform credential; treated as a hard failure rather than silently
            // sending the server a malformed response.
            guard let attestationObject = credential.rawAttestationObject else {
                throw NativePasskeyError.message("ASAuthorizationController returned no attestation object")
            }
            let response = PasskeyRegistrationBuilder.build(
                credentialID: credential.credentialID,
                clientDataJSON: credential.rawClientDataJSON,
                attestationObject: attestationObject
            )
            try await submitRegisterVerify(cookieHeader: cookieHeader, csrfToken: csrfToken, response: response, deviceName: deviceName)
            // Deliberately NOT remembered in the Keychain any more — a remembered id that outlives
            // its passkey is what broke native sign-in (see NativePasskeyAuth.run). Handed to the
            // page instead, which keeps its own per-device flag (passkeyDevice.ts).
            LaunchPhaseLog.mark("passkey-register-ok")
            return .registered(credentialId: response.id)
        } catch {
            let detail = NativePasskeyErrorReporting.describe(error)
            let code = NativePasskeyErrorReporting.code(for: error)
            Self.log.error("registration failed (code=\(code, privacy: .public)): \(detail, privacy: .public)")
            LaunchPhaseLog.mark("passkey-register-failed", "code=\(code) \(detail)")
            return .failed(code: code, reason: detail)
        }
    }

    private func fetchRegisterOptions(cookieHeader: String, csrfToken: String) async throws -> PasskeyRegistrationOptionsResponse {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/me/passkeys/register-options"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(csrfToken, forHTTPHeaderField: "X-CSRF-Token")
        request.setValue(AppConfig.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.throwIfNotOK(response, data: data)
        return try JSONDecoder().decode(PasskeyRegistrationOptionsResponse.self, from: data)
    }

    private func performCeremony(challenge: Data, name: String, userID: Data, excludedCredentialIDs: [Data]) async throws -> ASAuthorization {
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: AppConfig.baseURL.host ?? "family.tuppernet.co.uk")
        let request = provider.createCredentialRegistrationRequest(challenge: challenge, name: name, userID: userID)
        // `excludedCredentials` needs iOS 17.4+ (this app's deploymentTarget is 17.0) — on an
        // older OS this just skips the "don't let me re-register a credential I already have"
        // nicety; the server's own excludeCredentials check at registration time is itself
        // advisory (it can't force the platform to honour it), so nothing downstream depends on
        // this actually being set.
        if !excludedCredentialIDs.isEmpty, #available(iOS 17.4, *) {
            request.excludedCredentials = excludedCredentialIDs.map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
        }

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller

        defer { self.controller = nil }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            // No preferImmediatelyAvailableCredentials here — that option only applies to
            // assertion requests. A registration always needs Face ID/Touch ID confirmation.
            controller.performRequests()
        }
    }

    private func submitRegisterVerify(cookieHeader: String, csrfToken: String, response: RegistrationResponseJSON, deviceName: String) async throws {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/me/passkeys/register-verify"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(csrfToken, forHTTPHeaderField: "X-CSRF-Token")
        request.setValue(AppConfig.baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONEncoder().encode([
            "response": AnyEncodable(response),
            "name": AnyEncodable(deviceName),
        ])
        let (data, httpResponse) = try await URLSession.shared.data(for: request)
        try Self.throwIfNotOK(httpResponse, data: data)
    }

    private static func throwIfNotOK(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw NativePasskeyError.message("invalid response") }
        guard (200 ..< 300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw NativePasskeyError.message("HTTP \(http.statusCode): \(body)")
        }
    }
}

extension NativePasskeyRegistration: ASAuthorizationControllerDelegate {
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        continuation?.resume(returning: authorization)
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

extension NativePasskeyRegistration: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        anchorWindow ?? UIWindow()
    }
}
