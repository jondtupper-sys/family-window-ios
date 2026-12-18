import Foundation

/// WebAuthn's JSON encoding (`PublicKeyCredentialRequestOptionsJSON`, `AuthenticationResponseJSON`
/// — the shapes `@simplewebauthn/server` sends/expects) uses base64url throughout: `+`/`/` ->
/// `-`/`_`, no padding. Foundation's own `Data(base64Encoded:)`/`.base64EncodedString()` only
/// speak plain base64, so this is the one conversion point both directions go through.
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}
