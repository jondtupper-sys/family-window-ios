import Foundation

/// `POST /api/v1/me/passkeys/register-options` response shape (apps/api/src/routes/me.ts) —
/// `@simplewebauthn/server`'s `PublicKeyCredentialCreationOptionsJSON`. `user.id` and
/// `excludeCredentials[].id` are base64url, same as everywhere else in this contract.
struct PasskeyRegistrationOptionsResponse: Decodable {
    var options: PublicKeyCredentialCreationOptionsJSON
}

struct PublicKeyCredentialCreationOptionsJSON: Decodable {
    var challenge: String
    var user: PasskeyRegistrationUserJSON
    var excludeCredentials: [AllowedCredentialJSON]?
}

struct PasskeyRegistrationUserJSON: Decodable {
    var id: String
    var name: String
}

/// `POST /api/v1/me/passkeys/register-verify` request body's `response` field — WebAuthn's
/// `RegistrationResponseJSON`, matching `verifyRegistrationResponse`'s expected shape exactly
/// (same "must match the spec, not just satisfy the route's loose zod check" note as
/// AuthenticationResponseJSON in PasskeyAssertion.swift).
struct RegistrationResponseJSON: Encodable {
    var id: String
    var rawId: String
    var response: AttestationResponseJSON
    var type: String = "public-key"
    var clientExtensionResults: [String: String] = [:]
    var authenticatorAttachment: String = "platform"
}

struct AttestationResponseJSON: Encodable {
    var clientDataJSON: String
    var attestationObject: String
}

/// The pure, unit-testable half of native passkey registration — same boundary as
/// PasskeyAssertionBuilder: turning `ASAuthorizationPlatformPublicKeyCredentialRegistration`'s raw
/// bytes into the exact base64url JSON the server expects. The ASAuthorizationController
/// ceremony itself (NativePasskeyRegistration.swift) needs a real device and can't be exercised
/// headlessly.
enum PasskeyRegistrationBuilder {
    static func build(credentialID: Data, clientDataJSON: Data, attestationObject: Data) -> RegistrationResponseJSON {
        RegistrationResponseJSON(
            id: Base64URL.encode(credentialID),
            rawId: Base64URL.encode(credentialID),
            response: AttestationResponseJSON(
                clientDataJSON: Base64URL.encode(clientDataJSON),
                attestationObject: Base64URL.encode(attestationObject)
            )
        )
    }
}
