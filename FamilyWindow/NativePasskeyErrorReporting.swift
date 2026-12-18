import AuthenticationServices
import Foundation

/// Both native passkey ceremonies (NativePasskeyAuth's assertion, NativePasskeyRegistration's
/// registration) need the same thing on failure: the *exact* domain/code, not just whatever
/// `String(describing:)` or `localizedDescription` happens to produce for an ASAuthorizationError
/// (often just "The operation couldn't be completed", with the actually-useful bit — the numeric
/// code — silently dropped). Real bug this masked: a cancelled-looking failure reported back to
/// the web as the single bare word "cancelled" with zero other detail, indistinguishable from an
/// actual user cancellation, when the underlying cause (e.g. no matching platform credential —
/// see ADR/README's "Face ID sign-in fails" section) was something else entirely.
enum NativePasskeyErrorReporting {
    static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) code=\(nsError.code): \(nsError.localizedDescription)"
    }
}
