import AuthenticationServices
import XCTest

/// The `code` native hands the page (apps/web/src/lib/nativeBridge.ts `NativeResult.code`) is what
/// decides whether Jon sees nothing (automatic attempt), "Face ID isn't set up on this phone yet"
/// (explicit tap), or another friendly line — never the raw NSError text his screenshot showed.
final class NativePasskeyErrorReportingTests: XCTestCase {
    private func authError(_ code: Int, _ description: String = "The operation couldn’t be completed.") -> NSError {
        NSError(domain: ASAuthorizationError.errorDomain, code: code, userInfo: [NSLocalizedDescriptionKey: description])
    }

    func testCanceled1001IsNoCredential() {
        // Jon's exact screenshot: "com.apple.AuthenticationServices.AuthorizationError code=1001"
        XCTAssertEqual(ASAuthorizationError.canceled.rawValue, 1001)
        XCTAssertEqual(NativePasskeyErrorReporting.code(for: authError(1001)), "no_credential")
    }

    func testNotAssociatedFailureIsNotAssociated() {
        let error = authError(1004, "Application with identifier 6R76F5N4M8.uk.co.tuppernet.familywindow is not associated with domain family.tuppernet.co.uk")
        XCTAssertEqual(NativePasskeyErrorReporting.code(for: error), "not_associated")
    }

    func testOtherAuthorizationFailureIsFailed() {
        XCTAssertEqual(NativePasskeyErrorReporting.code(for: authError(1004, "Something else went wrong")), "failed")
    }

    func testMatchedExcludedCredentialIsAlreadyRegistered() {
        XCTAssertEqual(NativePasskeyErrorReporting.code(for: authError(1006)), "already_registered")
    }

    func testServerUnknownCredentialIsUnknownCredential() {
        let error = NativePasskeyError.message(#"HTTP 401: {"error":{"code":"unknown_credential","message":"…"}}"#)
        XCTAssertEqual(NativePasskeyErrorReporting.code(for: error), "unknown_credential")
    }

    func testNetworkErrorIsFailed() {
        XCTAssertEqual(NativePasskeyErrorReporting.code(for: URLError(.timedOut)), "failed")
    }

    func testDescribeKeepsDomainAndCode() {
        XCTAssertEqual(
            NativePasskeyErrorReporting.describe(authError(1001)),
            "com.apple.AuthenticationServices.AuthorizationError code=1001: The operation couldn’t be completed."
        )
    }
}
