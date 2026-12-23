import Foundation

/// Chunked uploads for big files — family.tuppernet.co.uk sits behind a Cloudflare Tunnel, which
/// refuses any single request over 100 MB, and a long iPhone video is often 150–400 MB. A hand copy
/// of family-window's `packages/shared/src/upload.ts` (planner, sizes, retry backoff); the server
/// side is `apps/api/src/routes/uploads.ts`. Keep the numbers in step with that file.
enum ChunkedUpload {
    /// Files bigger than this go chunked; smaller ones keep the single multipart POST.
    static let thresholdBytes = 16 * 1024 * 1024
    /// Per chunk. Also the extension's peak extra memory for an upload: one chunk is read at a time.
    static let chunkBytes = 8 * 1024 * 1024
    static let maxAttempts = 4

    struct Chunk: Equatable {
        let index: Int
        let offset: Int
        let length: Int
    }

    static func chunkCount(size: Int, chunkBytes: Int) -> Int {
        max(1, (size + chunkBytes - 1) / chunkBytes)
    }

    /// Every chunk of a `size`-byte file, skipping any the server already has.
    static func plan(size: Int, chunkBytes: Int, received: Set<Int> = []) -> [Chunk] {
        (0 ..< chunkCount(size: size, chunkBytes: chunkBytes)).compactMap { index in
            if received.contains(index) { return nil }
            let offset = index * chunkBytes
            return Chunk(index: index, offset: offset, length: min(chunkBytes, size - offset))
        }
    }

    /// 1 s, 2 s, 4 s ... capped at 15 s. `attempt` starts at 1.
    static func retryDelaySeconds(attempt: Int) -> Double {
        min(15, pow(2, Double(max(0, attempt - 1))))
    }

    /// Network errors (status 0), timeouts, rate limits and server errors are worth another go.
    static func isRetryable(status: Int) -> Bool {
        status == 0 || status == 408 || status == 429 || status >= 500
    }
}

struct UploadSessionView: Decodable {
    let uploadId: String
    let chunkBytes: Int
    let chunkCount: Int
    let received: [Int]
}
