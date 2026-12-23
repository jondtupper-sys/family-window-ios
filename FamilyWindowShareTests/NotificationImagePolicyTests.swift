import XCTest

/// The picture in a share notification (FamilyWindowNotifications/NotificationService.swift): only
/// our own signed thumbnail links are ever fetched, and only picture types iOS can attach.
final class NotificationImagePolicyTests: XCTestCase {
    private let good = "https://family.tuppernet.co.uk/api/v1/push/thumb/3f2a9c1e?exp=1800000000&sig=abc"

    func testOurOwnSignedThumbLinkIsAllowed() {
        XCTAssertEqual(NotificationImagePolicy.allowedURL(good)?.absoluteString, good)
    }

    func testAnythingElseIsIgnored() {
        for raw in [
            nil,
            "",
            "http://family.tuppernet.co.uk/api/v1/push/thumb/x?exp=1&sig=a", // not https
            "https://evil.example/api/v1/push/thumb/x", // another host
            "https://family.tuppernet.co.uk.evil.example/api/v1/push/thumb/x", // look-alike host
            "https://family.tuppernet.co.uk/api/v1/media/x/display", // another path
            "http://127.0.0.1:8580/api/v1/push/thumb/x", // local only in Debug
        ] {
            XCTAssertNil(NotificationImagePolicy.allowedURL(raw), raw ?? "nil")
        }
    }

    func testDebugMayUseALocalTestServer() {
        XCTAssertNotNil(NotificationImagePolicy.allowedURL("http://127.0.0.1:8580/api/v1/push/thumb/x?exp=1&sig=a", allowLocalDebugHosts: true))
        XCTAssertNil(NotificationImagePolicy.allowedURL("http://evil.example/api/v1/push/thumb/x", allowLocalDebugHosts: true))
    }

    func testOnlyPictureTypesIOSCanAttach() {
        XCTAssertEqual(NotificationImagePolicy.fileExtension(mime: "image/jpeg"), "jpg")
        XCTAssertEqual(NotificationImagePolicy.fileExtension(mime: "image/PNG; charset=binary"), "png")
        XCTAssertEqual(NotificationImagePolicy.fileExtension(mime: "image/gif"), "gif")
        XCTAssertNil(NotificationImagePolicy.fileExtension(mime: "text/html"))
        XCTAssertNil(NotificationImagePolicy.fileExtension(mime: nil))
    }

    func testSizeLimit() {
        XCTAssertTrue(NotificationImagePolicy.acceptableLength(-1))
        XCTAssertTrue(NotificationImagePolicy.acceptableLength(60_000))
        XCTAssertFalse(NotificationImagePolicy.acceptableLength(11 * 1024 * 1024))
    }
}
