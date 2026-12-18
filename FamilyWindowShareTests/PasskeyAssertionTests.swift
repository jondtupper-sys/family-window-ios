import XCTest

/// Brief: "Unit-test the base64url and JSON building against a fixture. You can't do a Face ID
/// ceremony in the simulator headlessly, so say so, and make it robust by design." This is the
/// boundary: PasskeyAssertionBuilder/Base64URL are pure data transformation with no OS/device
/// dependency, fully covered here; everything upstream of it (the real ASAuthorizationController
/// ceremony in NativePasskeyAuth.swift) genuinely cannot be exercised headlessly and is not
/// claimed to be.
final class PasskeyAssertionTests: XCTestCase {
    // Fixture bytes chosen to force both `+`/`-` and `/`/`_` substitution, and (the second one)
    // padding that must be added back on decode — not just happy-path ASCII-safe bytes.
    private let fixtureNoPadding = Data([0, 1, 2, 253, 254, 255]) // base64 "AAEC/f7/" -> url "AAEC_f7_"
    private let fixtureNoPaddingURL = "AAEC_f7_"
    private let fixtureWithPadding = Data([10, 20, 30, 40, 250]) // base64 "ChQeKPo=" -> url "ChQeKPo"
    private let fixtureWithPaddingURL = "ChQeKPo"

    func testEncodeMatchesKnownFixtures() {
        XCTAssertEqual(Base64URL.encode(fixtureNoPadding), fixtureNoPaddingURL)
        XCTAssertEqual(Base64URL.encode(fixtureWithPadding), fixtureWithPaddingURL)
    }

    func testDecodeMatchesKnownFixtures() {
        XCTAssertEqual(Base64URL.decode(fixtureNoPaddingURL), fixtureNoPadding)
        XCTAssertEqual(Base64URL.decode(fixtureWithPaddingURL), fixtureWithPadding)
    }

    func testEncodeDecodeRoundTripsForArbitraryBytes() {
        let original = Data((0 ... 255).map { UInt8($0) }) // every byte value, so every base64 alphabet position is exercised
        let encoded = Base64URL.encode(original)
        XCTAssertFalse(encoded.contains("+"))
        XCTAssertFalse(encoded.contains("/"))
        XCTAssertFalse(encoded.contains("="))
        XCTAssertEqual(Base64URL.decode(encoded), original)
    }

    /// Exercises the exact shape `verifyAuthenticationResponse` on the server expects
    /// (apps/api/src/routes/auth.ts's `/passkey/login`) — id/rawId identical and base64url, a
    /// nested `response` object, `type: "public-key"`, and `userHandle` present only when the
    /// ceremony actually returned one (a resident/discoverable credential always includes it; a
    /// non-discoverable one may not).
    func testBuildProducesTheExactServerExpectedShape() throws {
        let credentialID = fixtureNoPadding
        let clientDataJSON = Data("{\"type\":\"webauthn.get\",\"challenge\":\"abc\",\"origin\":\"https://family.tuppernet.co.uk\"}".utf8)
        let authenticatorData = fixtureWithPadding
        let signature = Data([1, 2, 3])
        let userHandle = Data([9, 9, 9])

        let built = PasskeyAssertionBuilder.build(
            credentialID: credentialID,
            clientDataJSON: clientDataJSON,
            authenticatorData: authenticatorData,
            signature: signature,
            userHandle: userHandle
        )

        XCTAssertEqual(built.id, fixtureNoPaddingURL)
        XCTAssertEqual(built.rawId, fixtureNoPaddingURL)
        XCTAssertEqual(built.id, built.rawId) // same credential, same encoding — must never diverge
        XCTAssertEqual(built.type, "public-key")
        XCTAssertEqual(built.authenticatorAttachment, "platform")
        XCTAssertEqual(built.response.clientDataJSON, Base64URL.encode(clientDataJSON))
        XCTAssertEqual(built.response.authenticatorData, fixtureWithPaddingURL)
        XCTAssertEqual(built.response.signature, Base64URL.encode(signature))
        XCTAssertEqual(built.response.userHandle, Base64URL.encode(userHandle))

        // Round-trips through the exact encoder the real network call uses, and back through
        // JSONSerialization, to prove the wire format really is what the field names promise —
        // not just that the Swift struct's properties hold the right strings.
        let data = try JSONEncoder().encode(built)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["id"] as? String, fixtureNoPaddingURL)
        XCTAssertEqual(json["type"] as? String, "public-key")
        let response = try XCTUnwrap(json["response"] as? [String: Any])
        XCTAssertEqual(response["authenticatorData"] as? String, fixtureWithPaddingURL)
        XCTAssertEqual(response["userHandle"] as? String, Base64URL.encode(userHandle))
    }

    func testBuildOmitsNothingWhenUserHandleIsNil() throws {
        let built = PasskeyAssertionBuilder.build(
            credentialID: fixtureNoPadding,
            clientDataJSON: Data("{}".utf8),
            authenticatorData: Data([1]),
            signature: Data([2]),
            userHandle: nil
        )
        XCTAssertNil(built.response.userHandle)

        let data = try JSONEncoder().encode(built)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let response = try XCTUnwrap(json["response"] as? [String: Any])
        XCTAssertNil(response["userHandle"]) // JSONEncoder drops nil Optionals entirely, not `null`
    }
}
