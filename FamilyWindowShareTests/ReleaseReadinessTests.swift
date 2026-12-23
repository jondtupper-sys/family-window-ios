import XCTest

/// TestFlight prep: which APNs host this install's token belongs to (ApsEnvironment), and the
/// diagnostics upload never carrying anything credential-shaped (DiagnosticsRedaction).
final class ReleaseReadinessTests: XCTestCase {
    /// A provisioning profile is a CMS envelope around an XML plist; binary junk on both sides is
    /// what the parser has to see past.
    private func profile(aps: String?) -> Data {
        let entitlement = aps.map { "<key>aps-environment</key><string>\($0)</string>" } ?? ""
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>Name</key><string>iOS Team Provisioning Profile</string>
        <key>Entitlements</key><dict>\(entitlement)<key>application-identifier</key><string>6R76F5N4M8.uk.co.tuppernet.familywindow</string></dict></dict></plist>
        """
        return Data([0x30, 0x82, 0x0F, 0xA1, 0x06, 0x09, 0xFF, 0x00]) + Data(xml.utf8) + Data([0xA0, 0x82, 0x00, 0x01, 0xFE])
    }

    func testXcodeDevelopmentInstallIsSandbox() {
        XCTAssertEqual(ApsEnvironment.apsEntitlement(fromProfile: profile(aps: "development")), "development")
        XCTAssertEqual(ApsEnvironment.environment(profileData: profile(aps: "development"), isSimulator: false, isDebugBuild: true), "sandbox")
    }

    func testProductionSignedProfileIsProductionEvenInADebugBuild() {
        XCTAssertEqual(ApsEnvironment.environment(profileData: profile(aps: "production"), isSimulator: false, isDebugBuild: true), "production")
    }

    /// TestFlight / App Store: Apple strips embedded.mobileprovision.
    func testNoProfileOnADeviceIsProduction() {
        XCTAssertEqual(ApsEnvironment.environment(profileData: nil, isSimulator: false, isDebugBuild: false), "production")
        XCTAssertEqual(ApsEnvironment.environment(profileData: nil, isSimulator: false, isDebugBuild: true), "production")
    }

    func testSimulatorIsSandbox() {
        XCTAssertEqual(ApsEnvironment.environment(profileData: nil, isSimulator: true, isDebugBuild: true), "sandbox")
    }

    func testUnreadableProfileFallsBackToTheBuildConfiguration() {
        let junk = Data([0x00, 0x01, 0x02])
        XCTAssertEqual(ApsEnvironment.environment(profileData: junk, isSimulator: false, isDebugBuild: true), "sandbox")
        XCTAssertEqual(ApsEnvironment.environment(profileData: junk, isSimulator: false, isDebugBuild: false), "production")
        XCTAssertEqual(ApsEnvironment.environment(profileData: profile(aps: nil), isSimulator: false, isDebugBuild: false), "production")
    }

    func testRedactsCredentialShapedText() {
        let secret = String(repeating: "ab12", count: 16) // 64 hex, like every secret this app holds
        XCTAssertEqual(DiagnosticsRedaction.scrub("GET /?token=\(secret)&x=1"), "GET /?token=[redacted]&x=1")
        XCTAssertEqual(DiagnosticsRedaction.scrub("open /reset-password?resetToken=abc"), "open /reset-password?resetToken=[redacted]")
        XCTAssertEqual(DiagnosticsRedaction.scrub("Cookie: fw_session=zzz; other=1"), "Cookie: fw_session=[redacted]; other=1")
        XCTAssertEqual(DiagnosticsRedaction.scrub("Authorization: Bearer abc.def-ghi"), "Authorization: Bearer [redacted]")
        XCTAssertEqual(DiagnosticsRedaction.scrub(#"HTTP 201: {"id":"k1","key":"s3cret"}"#), #"HTTP 201: {"id":"k1","key":"[redacted]"}"#)
        XCTAssertEqual(DiagnosticsRedaction.scrub("value \(secret) end"), "value [hex] end")
    }

    func testLeavesOrdinaryDiagnosticsAlone() {
        for text in ["faceid-ok", "device-key none status=-25300 protected=-25308", "key-store save=0 id=0", "js:me-failed unauthorized", "LAError=-6", "device-signin-failed code=device_key_invalid",
                     "keyId=3f2a9c1e-7b4d-4e8a-9c1f-2b3d4e5f6a7b"] {
            XCTAssertEqual(DiagnosticsRedaction.scrub(text), text, text)
        }
    }

    // MARK: - Push token follows whoever is signed in

    func testTokenIsResentForEveryNewSessionOnly() {
        var tracker = PushSessionTracker()
        XCTAssertFalse(tracker.shouldResubmit(sessionValue: nil), "signed out: nothing to send")
        XCTAssertTrue(tracker.shouldResubmit(sessionValue: "kathryn-1"))
        XCTAssertFalse(tracker.shouldResubmit(sessionValue: "kathryn-1"), "same session: already sent")
        XCTAssertFalse(tracker.shouldResubmit(sessionValue: nil), "signed out")
        XCTAssertTrue(tracker.shouldResubmit(sessionValue: "sarah-1"), "phone handed to someone else")
        XCTAssertTrue(tracker.shouldResubmit(sessionValue: "kathryn-2"), "signed back in")
    }
}
