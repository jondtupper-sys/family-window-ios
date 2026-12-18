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
enum NativePasskeyError: Error {
    case message(String)
}

/// Lives in FamilyWindowShared (not because the Share Extension needs it) so the hostless
/// FamilyWindowShareTests target can unit-test the classification the web page relies on.
enum NativePasskeyErrorReporting {
    static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) code=\(nsError.code): \(nsError.localizedDescription)"
    }

    /// The page-facing classification (apps/web/src/lib/nativeBridge.ts `NativeResult.code`).
    /// ASAuthorizationError.canceled (1001) is what iOS returns both when the person closes the
    /// sheet and when there is no passkey for this app at all (the sheet that read "You don't
    /// have any passwords or passkeys saved for this app" ends in exactly this) — the two can't
    /// be told apart, so both are `no_credential`, which the page words as "Face ID isn't set up
    /// on this phone yet" on a tap and shows nothing for on the automatic attempt.
    static func code(for error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == ASAuthorizationError.errorDomain {
            switch nsError.code {
            case ASAuthorizationError.canceled.rawValue:
                return "no_credential"
            case 1006: // ASAuthorizationError.matchedExcludedCredential (iOS 18 SDK name)
                return "already_registered"
            default:
                let text = "\(nsError.localizedDescription) \(nsError.userInfo)".lowercased()
                return text.contains("not associated") ? "not_associated" : "failed"
            }
        }
        if case NativePasskeyError.message(let message) = error, message.contains("unknown_credential") {
            return "unknown_credential"
        }
        return "failed"
    }
}
