import Foundation

/// `POST /api/v1/auth/passkey/login-options` response shape (apps/api/src/routes/auth.ts) —
/// `@simplewebauthn/server`'s `PublicKeyCredentialRequestOptionsJSON`, base64url throughout.
struct PasskeyLoginOptionsResponse: Decodable {
    var options: PublicKeyCredentialRequestOptionsJSON
    var flowId: String
}

struct PublicKeyCredentialRequestOptionsJSON: Decodable {
    var challenge: String
    var allowCredentials: [AllowedCredentialJSON]?
}

struct AllowedCredentialJSON: Decodable {
    var id: String
}

/// `POST /api/v1/auth/passkey/login` request body's `response` field — WebAuthn's
/// `AuthenticationResponseJSON`, exactly what `verifyAuthenticationResponse` on the server
/// expects (the server's own zod validation only requires `.id`; the real shape check happens
/// inside that library call, so this must match the spec precisely, not just satisfy the route).
struct AuthenticationResponseJSON: Encodable {
    var id: String
    var rawId: String
    var response: AssertionResponseJSON
    var type: String = "public-key"
    var clientExtensionResults: [String: String] = [:]
    var authenticatorAttachment: String = "platform"
}

struct AssertionResponseJSON: Encodable {
    var clientDataJSON: String
    var authenticatorData: String
    var signature: String
    var userHandle: String?
}

/// The one pure, unit-testable piece of the native passkey ceremony: turning the raw bytes
/// `ASAuthorizationPlatformPublicKeyCredentialAssertion` hands back into the exact base64url
/// JSON shape the server expects. Everything else around this (running the actual
/// ASAuthorizationController ceremony) needs a real device/Face ID and can't be exercised
/// headlessly — this function is where that boundary is drawn deliberately, so the one part
/// that's pure data transformation is fully covered even though the OS-level ceremony isn't.
enum PasskeyAssertionBuilder {
    static func build(
        credentialID: Data,
        clientDataJSON: Data,
        authenticatorData: Data,
        signature: Data,
        userHandle: Data?
    ) -> AuthenticationResponseJSON {
        AuthenticationResponseJSON(
            id: Base64URL.encode(credentialID),
            rawId: Base64URL.encode(credentialID),
            response: AssertionResponseJSON(
                clientDataJSON: Base64URL.encode(clientDataJSON),
                authenticatorData: Base64URL.encode(authenticatorData),
                signature: Base64URL.encode(signature),
                userHandle: userHandle.map(Base64URL.encode)
            )
        )
    }
}
