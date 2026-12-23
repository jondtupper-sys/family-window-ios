import XCTest

/// The Share Extension's chunk planner must agree with family-window's
/// (`packages/shared/src/upload.test.ts`) — same chunks, same sizes, same backoff.
final class ChunkedUploadTests: XCTestCase {
    private let MiB = 1024 * 1024

    func testPlanCoversTheFileOnceWithAShortLastChunk() {
        let size = 20 * MiB + 123
        let chunks = ChunkedUpload.plan(size: size, chunkBytes: 8 * MiB)
        XCTAssertEqual(chunks, [
            .init(index: 0, offset: 0, length: 8 * MiB),
            .init(index: 1, offset: 8 * MiB, length: 8 * MiB),
            .init(index: 2, offset: 16 * MiB, length: 4 * MiB + 123),
        ])
        XCTAssertEqual(chunks.map(\.length).reduce(0, +), size)
    }

    func testExactMultipleAndTinyFile() {
        XCTAssertEqual(ChunkedUpload.plan(size: 16 * MiB, chunkBytes: 8 * MiB).count, 2)
        XCTAssertEqual(ChunkedUpload.plan(size: 10, chunkBytes: 8 * MiB), [.init(index: 0, offset: 0, length: 10)])
    }

    func testSkipsChunksTheServerAlreadyHas() {
        XCTAssertEqual(ChunkedUpload.plan(size: 30, chunkBytes: 10, received: [0, 2]).map(\.index), [1])
        XCTAssertTrue(ChunkedUpload.plan(size: 30, chunkBytes: 10, received: [0, 1, 2]).isEmpty)
    }

    func testBackoffAndRetryableStatuses() {
        XCTAssertEqual([1, 2, 3, 4, 5, 9].map { ChunkedUpload.retryDelaySeconds(attempt: $0) }, [1, 2, 4, 8, 15, 15])
        XCTAssertTrue([0, 408, 429, 500, 524].allSatisfy { ChunkedUpload.isRetryable(status: $0) })
        XCTAssertFalse([400, 401, 403, 404, 409, 413, 415].contains { ChunkedUpload.isRetryable(status: $0) })
    }

    func testSizesStayWellUnderCloudflaresLimit() {
        XCTAssertEqual(ChunkedUpload.chunkBytes, 8 * MiB)
        XCTAssertEqual(ChunkedUpload.thresholdBytes, 16 * MiB)
        XCTAssertLessThan(ChunkedUpload.chunkBytes, 50 * MiB)
    }
}
