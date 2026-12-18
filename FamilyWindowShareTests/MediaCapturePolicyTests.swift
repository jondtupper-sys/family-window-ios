import XCTest

final class MediaCapturePolicyTests: XCTestCase {
    private let production = URL(string: "https://family.tuppernet.co.uk")!

    private func grant(_ proto: String = "https", _ host: String = "family.tuppernet.co.uk", port: Int = 0, mic: Bool = true, mainFrame: Bool = true, base: URL? = nil) -> Bool {
        MediaCapturePolicy.shouldGrant(originProtocol: proto, originHost: host, originPort: port, isMicrophoneOnly: mic, isMainFrame: mainFrame, appBaseURL: base ?? production)
    }

    func testGrantsTheMicrophoneToTheAppsOwnSite() {
        XCTAssertTrue(grant())
        XCTAssertTrue(grant(port: 443))
        XCTAssertTrue(grant("https", "FAMILY.tuppernet.co.uk"))
    }

    func testDeniesAnyOtherSiteSchemeOrPort() {
        XCTAssertFalse(grant("https", "evil.example"))
        XCTAssertFalse(grant("https", "family.tuppernet.co.uk.evil.example"))
        XCTAssertFalse(grant("http", "family.tuppernet.co.uk"))
        XCTAssertFalse(grant(port: 8443))
    }

    func testDeniesTheCameraAndIframes() {
        XCTAssertFalse(grant(mic: false))
        XCTAssertFalse(grant(mainFrame: false))
    }

    func testFollowsALocalDebugOverride() {
        let local = URL(string: "http://127.0.0.1:8580")!
        XCTAssertTrue(grant("http", "127.0.0.1", port: 8580, base: local))
        XCTAssertFalse(grant("http", "127.0.0.1", port: 8581, base: local))
        XCTAssertFalse(grant(base: local))
    }
}
