import Foundation
import WebKit

/// Serves picked-photo bytes to the web page via a custom `fwnative://picked/<id>` scheme — the
/// web's existing share flow (people, preview, upload queue) stays completely unchanged; it just
/// fetches these URLs like any other resource and builds `File`/`Blob` objects from the result.
/// Brief's option (b), chosen over (a, a new staging-upload endpoint) because it needs no new
/// server-side upload work and keeps the web's own flow untouched.
///
/// **Needs one server-side change (504, apps/api/src/middleware/security.ts):** the page's CSP
/// (`connectSrc: ["'self'"]`, plus `imgSrc`/`mediaSrc` for direct previews) blocks
/// `fetch('fwnative://...')` unless `fwnative:` is added — see the README's picker section.
///
/// Streams the file in 1MB chunks from a background queue rather than reading it whole: a picked
/// 4K video can be hundreds of MB, and `Data(contentsOf:)` of that on the main thread (the first
/// version) would stall the UI and risk a memory kill. Every response carries
/// `Access-Control-Allow-Origin: *` — the page is https://family.tuppernet.co.uk fetching a
/// different scheme, so WebKit applies CORS to it like any cross-origin fetch.
@MainActor
final class NativeFileSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "fwnative"
    static let shared = NativeFileSchemeHandler()
    nonisolated static let chunkSize = 1 << 20

    struct Entry {
        let fileURL: URL
        let mime: String
    }

    private(set) var registry: [String: Entry] = [:]
    /// Tasks WebKit has stopped (page navigated away, fetch aborted). Calling didReceive/didFinish
    /// on a stopped task raises an Objective-C exception, so every delivery checks this first.
    private var stoppedTasks = Set<ObjectIdentifier>()
    private let ioQueue = DispatchQueue(label: "uk.co.tuppernet.familywindow.fwnative-io", qos: .userInitiated)

    func register(id: String, fileURL: URL, mime: String) {
        registry[id] = Entry(fileURL: fileURL, mime: mime)
    }

    /// Called before starting a new (non-append) pick — the previous batch's temp files and
    /// registry entries are done being useful once a new one begins.
    func clearAll() {
        for (_, entry) in registry {
            try? FileManager.default.removeItem(at: entry.fileURL)
        }
        registry.removeAll()
    }

    /// The exact response headers for a picked file — split out so they're unit-testable.
    static func responseHeaders(mime: String, length: Int) -> [String: String] {
        [
            "Content-Type": mime,
            "Content-Length": String(length),
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-store",
        ]
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let id = PickedFileScheme.id(from: url),
              let entry = registry[id],
              let attributes = try? FileManager.default.attributesOfItem(atPath: entry.fileURL.path),
              let length = (attributes[.size] as? NSNumber)?.intValue,
              let handle = try? FileHandle(forReadingFrom: entry.fileURL)
        else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let key = ObjectIdentifier(urlSchemeTask)
        stoppedTasks.remove(key)
        guard let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: Self.responseHeaders(mime: entry.mime, length: length)
        ) else {
            urlSchemeTask.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        urlSchemeTask.didReceive(response)
        streamNextChunk(handle: handle, task: urlSchemeTask, key: key)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        stoppedTasks.insert(ObjectIdentifier(urlSchemeTask))
    }

    /// WKURLSchemeTask isn't Sendable; it is only ever *touched* on the main thread here (the
    /// background hop only reads the file), so carrying it across is safe.
    private final class TaskBox: @unchecked Sendable {
        let task: WKURLSchemeTask
        init(_ task: WKURLSchemeTask) { self.task = task }
    }

    /// Reads one chunk off the main thread, delivers it on the main thread, repeats.
    private func streamNextChunk(handle: FileHandle, task: WKURLSchemeTask, key: ObjectIdentifier) {
        let box = TaskBox(task)
        let chunkSize = Self.chunkSize
        ioQueue.async { [weak self] in
            let result = Result { try handle.read(upToCount: chunkSize) }
            DispatchQueue.main.async {
                let task = box.task
                guard let self else { return }
                if self.stoppedTasks.contains(key) {
                    self.stoppedTasks.remove(key)
                    try? handle.close()
                    return
                }
                switch result {
                case .success(let chunk?) where !chunk.isEmpty:
                    task.didReceive(chunk)
                    self.streamNextChunk(handle: handle, task: task, key: key)
                case .success:
                    try? handle.close()
                    task.didFinish()
                case .failure(let error):
                    // Never a silently truncated file: the page's fetch() rejects instead.
                    try? handle.close()
                    task.didFailWithError(error)
                }
            }
        }
    }
}
