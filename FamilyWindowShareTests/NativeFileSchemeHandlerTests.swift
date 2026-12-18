import WebKit
import XCTest

/// The native photo picker hands the page `fwnative://picked/<id>` URLs, and the page `fetch()`es
/// them (README "Native photo picker"). These exercise the real handler end to end with a fake
/// WKURLSchemeTask — everything short of a WebKit page actually issuing the fetch.
@MainActor
final class NativeFileSchemeHandlerTests: XCTestCase {
    private final class FakeTask: NSObject, WKURLSchemeTask {
        let request: URLRequest
        var response: URLResponse?
        var received = Data()
        var finished = false
        var error: Error?
        var onDone: (() -> Void)?
        var onFirstChunk: (() -> Void)?

        init(url: URL) { request = URLRequest(url: url) }
        func didReceive(_ response: URLResponse) { self.response = response }
        func didReceive(_ data: Data) {
            let first = received.isEmpty
            received.append(data)
            if first { onFirstChunk?() }
        }
        func didFinish() { finished = true; onDone?() }
        func didFailWithError(_ error: Error) { self.error = error; onDone?() }
    }

    private var tempFiles: [URL] = []

    override func tearDown() async throws {
        for url in tempFiles { try? FileManager.default.removeItem(at: url) }
        NativeFileSchemeHandler.shared.clearAll()
    }

    private func makeFile(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let data = Data((0 ..< bytes).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try data.write(to: url)
        tempFiles.append(url)
        return url
    }

    func testURLRoundTrip() throws {
        let url = try XCTUnwrap(PickedFileScheme.url(scheme: "fwnative", id: "ABC-123"))
        XCTAssertEqual(url.absoluteString, "fwnative://picked/ABC-123")
        XCTAssertEqual(PickedFileScheme.id(from: url), "ABC-123")
    }

    func testIdRejectsOtherShapes() {
        XCTAssertNil(PickedFileScheme.id(from: URL(string: "fwnative://other/ABC")!))
        XCTAssertNil(PickedFileScheme.id(from: URL(string: "fwnative://picked/")!))
        XCTAssertNil(PickedFileScheme.id(from: URL(string: "fwnative://picked/a/b")!))
    }

    func testResponseHeadersAllowCrossOriginFetch() {
        let headers = NativeFileSchemeHandler.responseHeaders(mime: "image/jpeg", length: 42)
        XCTAssertEqual(headers["Access-Control-Allow-Origin"], "*")
        XCTAssertEqual(headers["Content-Type"], "image/jpeg")
        XCTAssertEqual(headers["Content-Length"], "42")
    }

    func testStreamsAMultiChunkFileByteForByte() async throws {
        let size = NativeFileSchemeHandler.chunkSize * 2 + 12_345
        let file = try makeFile(bytes: size)
        NativeFileSchemeHandler.shared.register(id: "big", fileURL: file, mime: "image/jpeg")
        let task = FakeTask(url: URL(string: "fwnative://picked/big")!)
        let done = expectation(description: "finished")
        task.onDone = { done.fulfill() }

        NativeFileSchemeHandler.shared.webView(WKWebView(), start: task)
        await fulfillment(of: [done], timeout: 10)

        XCTAssertNil(task.error)
        XCTAssertTrue(task.finished)
        XCTAssertEqual(task.received, try Data(contentsOf: file))
        let http = try XCTUnwrap(task.response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Length"), String(size))
        XCTAssertEqual(http.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")
    }

    func testUnknownIdFails() async {
        let task = FakeTask(url: URL(string: "fwnative://picked/nope")!)
        NativeFileSchemeHandler.shared.webView(WKWebView(), start: task)
        XCTAssertNotNil(task.error)
        XCTAssertNil(task.response)
    }

    func testStopMidStreamNeverDeliversMore() async throws {
        let file = try makeFile(bytes: NativeFileSchemeHandler.chunkSize * 3)
        NativeFileSchemeHandler.shared.register(id: "stopme", fileURL: file, mime: "video/quicktime")
        let task = FakeTask(url: URL(string: "fwnative://picked/stopme")!)
        let webView = WKWebView()
        task.onFirstChunk = { NativeFileSchemeHandler.shared.webView(webView, stop: task) }

        NativeFileSchemeHandler.shared.webView(webView, start: task)
        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertEqual(task.received.count, NativeFileSchemeHandler.chunkSize, "exactly the one chunk delivered before stop")
        XCTAssertFalse(task.finished)
        XCTAssertNil(task.error)
    }

    func testClearAllDeletesTempFilesAndForgetsIds() throws {
        let file = try makeFile(bytes: 10)
        NativeFileSchemeHandler.shared.register(id: "x", fileURL: file, mime: "image/jpeg")
        NativeFileSchemeHandler.shared.clearAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(NativeFileSchemeHandler.shared.registry["x"])
    }
}
