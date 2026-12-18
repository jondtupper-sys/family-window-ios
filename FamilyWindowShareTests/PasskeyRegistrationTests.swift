import XCTest

/// Same boundary as PasskeyAssertionTests: PasskeyRegistrationBuilder is pure data
/// transformation with no OS/device dependency, so it's fully covered here. The real
/// ASAuthorizationController registration ceremony (NativePasskeyRegistration.swift) needs a
/// real device's Face ID/Touch ID and cannot be exercised headlessly — not claimed to be.
final class PasskeyRegistrationTests: XCTestCase {
    private let fixtureNoPadding = Data([0, 1, 2, 253, 254, 255]) // base64 "AAEC/f7/" -> url "AAEC_f7_"
    private let fixtureNoPaddingURL = "AAEC_f7_"

    /// Exercises the exact shape `verifyRegistrationResponse` on the server expects
    /// (apps/api/src/routes/me.ts's `/passkeys/register-verify`) — id/rawId identical and
    /// base64url, a nested `response` object with `attestationObject`, `type: "public-key"`.
    func testBuildProducesTheExactServerExpectedShape() throws {
        let credentialID = fixtureNoPadding
        let clientDataJSON = Data("{\"type\":\"webauthn.create\",\"challenge\":\"abc\",\"origin\":\"https://family.tuppernet.co.uk\"}".utf8)
        let attestationObject = Data([10, 20, 30, 40, 250])

        let built = PasskeyRegistrationBuilder.build(
            credentialID: credentialID,
            clientDataJSON: clientDataJSON,
            attestationObject: attestationObject
        )

        XCTAssertEqual(built.id, fixtureNoPaddingURL)
        XCTAssertEqual(built.rawId, fixtureNoPaddingURL)
        XCTAssertEqual(built.id, built.rawId) // same credential, same encoding — must never diverge
        XCTAssertEqual(built.type, "public-key")
        XCTAssertEqual(built.authenticatorAttachment, "platform")
        XCTAssertEqual(built.response.clientDataJSON, Base64URL.encode(clientDataJSON))
        XCTAssertEqual(built.response.attestationObject, Base64URL.encode(attestationObject))

        // Round-trips through the exact encoder the real network call uses, and back through
        // JSONSerialization, to prove the wire format really is what the field names promise.
        let data = try JSONEncoder().encode(built)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["id"] as? String, fixtureNoPaddingURL)
        XCTAssertEqual(json["type"] as? String, "public-key")
        let response = try XCTUnwrap(json["response"] as? [String: Any])
        XCTAssertEqual(response["attestationObject"] as? String, Base64URL.encode(attestationObject))
        XCTAssertNil(response["authenticatorData"]) // registration's response shape has no such field — assertion-only
    }
}
