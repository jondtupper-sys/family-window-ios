import XCTest

/// The Share Extension's pre-upload video length check must match the web share wizard's
/// (`packages/shared/src/video.test.ts` in family-window) number for number, word for word.
final class ShareVideoLimitTests: XCTestCase {
    func testLimitIsThreeMinutesWithASecondOfSlack() {
        XCTAssertEqual(ShareVideoLimit.maxSeconds, 180)
        XCTAssertFalse(ShareVideoLimit.isTooLong(59))
        XCTAssertFalse(ShareVideoLimit.isTooLong(180))
        XCTAssertFalse(ShareVideoLimit.isTooLong(180.6))
        XCTAssertTrue(ShareVideoLimit.isTooLong(181.2))
        XCTAssertFalse(ShareVideoLimit.isTooLong(.nan))
    }

    func testClipLengthWording() {
        XCTAssertEqual(ShareVideoLimit.formatClipLength(45), "45 s")
        XCTAssertEqual(ShareVideoLimit.formatClipLength(134), "2 min 14 s")
        XCTAssertEqual(ShareVideoLimit.formatClipLength(240), "4 min")
        XCTAssertEqual(ShareVideoLimit.formatClipLength(180.2), "3 min 1 s")
    }

    func testMessageMatchesTheWebWizard() {
        XCTAssertEqual(
            ShareVideoLimit.tooLongMessage(254),
            "This video is 4 min 14 s \u{2014} the frame can show videos up to 3 minutes. Trim it in Photos first (Edit \u{2192} drag the ends), then share it again."
        )
    }

    func testPartitionStopsOnlyTooLongVideos() {
        struct Item { let name: String; let isVideo: Bool; let duration: Double? }
        let items = [
            Item(name: "photo", isVideo: false, duration: nil),
            Item(name: "short", isVideo: true, duration: 42),
            Item(name: "long", isVideo: true, duration: 254),
            Item(name: "unknown", isVideo: true, duration: nil),
        ]
        let (accepted, messages) = ShareVideoLimit.partition(items, isVideo: { $0.isVideo }, duration: { $0.duration })
        XCTAssertEqual(accepted.map(\.name), ["photo", "short", "unknown"])
        XCTAssertEqual(messages.count, 1)
        XCTAssertTrue(messages[0].hasPrefix("This video is 4 min 14 s"))
    }

    @MainActor
    func testViewModelCarriesTheMessagesAndSendsOnlyTheRest() {
        let model = ShareSheetViewModel(attachments: [], tooLongMessages: ["This video is 4 min 14 s"])
        XCTAssertEqual(model.tooLongMessages, ["This video is 4 min 14 s"])
        XCTAssertTrue(model.attachments.isEmpty)
    }
}
