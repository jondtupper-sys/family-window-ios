import Foundation

struct UploadMeta: Encodable {
    var people: [Person]
    var caption: String
    var eventDate: EventDate
    var place: String
    var fit: String = "contain"
}

enum APIError: Error {
    case http(status: Int, body: String)
    case invalidResponse
}

/// Talks to the bearer-token-scoped endpoints the Share Extension uses
/// (`apps/api/src/routes/appUpload.ts`): `POST /api/v1/content` and
/// `GET /api/v1/content/known-people`, plus the chunked-upload routes for big files
/// (`apps/api/src/routes/uploads.ts`). No cookies, no CSRF — a plain
/// `Authorization: Bearer <token>` header, exactly what that route expects.
enum APIClient {
    static func fetchKnownPeople(token: String) async throws -> [Person] {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/content/known-people"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        try throwIfNotOK(response, data: data)
        return try JSONDecoder().decode(KnownPeopleResponse.self, from: data).people
    }

    /// Streams the multipart body from disk rather than building it in memory —
    /// load-bearing for the Share Extension's tight memory ceiling with a large
    /// video attachment (brief: "respect extension memory limits (stream from
    /// the file URL)"). Composes the header/footer as small in-memory `Data`,
    /// then copies the source file's bytes across in fixed-size chunks via
    /// `FileHandle`, so peak memory never scales with the attachment's size.
    static func uploadContent(
        token: String,
        fileURL: URL,
        filename: String,
        mimeType: String,
        meta: UploadMeta,
        progress: ((Double) -> Void)? = nil
    ) async throws -> Data {
        // Big files (long videos) go chunked: Cloudflare refuses any request over 100 MB.
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? Int ?? 0
        if size > ChunkedUpload.thresholdBytes {
            return try await uploadContentChunked(token: token, fileURL: fileURL, size: size, filename: filename, mimeType: mimeType, meta: meta, progress: progress)
        }
        let boundary = "FamilyWindowBoundary-\(UUID().uuidString)"
        let metaJSON = try JSONEncoder().encode(meta)

        let bodyFileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".multipart")
        FileManager.default.createFile(atPath: bodyFileURL.path, contents: nil)
        let writer = try FileHandle(forWritingTo: bodyFileURL)
        defer { try? writer.close() }

        func write(_ string: String) throws {
            try writer.write(contentsOf: Data(string.utf8))
        }

        try write("--\(boundary)\r\n")
        try write("Content-Disposition: form-data; name=\"meta\"\r\n\r\n")
        try writer.write(contentsOf: metaJSON)
        try write("\r\n--\(boundary)\r\n")
        try write("Content-Disposition: form-data; name=\"files\"; filename=\"\(filename)\"\r\n")
        try write("Content-Type: \(mimeType)\r\n\r\n")

        let reader = try FileHandle(forReadingFrom: fileURL)
        let totalBytes: Int? = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? Int
        var copied = 0
        let chunkSize = 1 * 1024 * 1024
        while true {
            let chunk = try reader.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            try writer.write(contentsOf: chunk)
            copied += chunk.count
            if let totalBytes, totalBytes > 0 {
                progress?(Double(copied) / Double(totalBytes))
            }
        }
        try reader.close()

        try write("\r\n--\(boundary)--\r\n")
        try writer.close()
        defer { try? FileManager.default.removeItem(at: bodyFileURL) }

        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/content"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: bodyFileURL)
        try throwIfNotOK(response, data: data)
        return data
    }

    /// The chunked path (server: `apps/api/src/routes/uploads.ts`): start a session, PUT each
    /// chunk, then "complete". Reads one chunk at a time from the file URL — never the whole video
    /// — so the extension's extra memory is one chunk (8 MiB). A failed chunk is retried with
    /// backoff; if "complete" reports chunks missing, just those are sent again, once.
    static func uploadContentChunked(
        token: String,
        fileURL: URL,
        size: Int,
        filename: String,
        mimeType: String,
        meta: UploadMeta,
        progress: ((Double) -> Void)? = nil
    ) async throws -> Data {
        struct Start: Encodable {
            let filename: String
            let size: Int
            let mime: String
            let chunkBytes: Int
            let meta: UploadMeta
        }
        let startBody = try JSONEncoder().encode(Start(filename: filename, size: size, mime: mimeType, chunkBytes: ChunkedUpload.chunkBytes, meta: meta))
        let session: UploadSessionView = try JSONDecoder().decode(
            UploadSessionView.self,
            from: try await withRetries { try await send(token: token, method: "POST", path: "/api/v1/content/uploads", json: startBody) }
        )

        let reader = try FileHandle(forReadingFrom: fileURL)
        defer { try? reader.close() }
        var done = 0
        func sendChunks(received: [Int]) async throws {
            for chunk in ChunkedUpload.plan(size: size, chunkBytes: session.chunkBytes, received: Set(received)) {
                try reader.seek(toOffset: UInt64(chunk.offset))
                guard let bytes = try reader.read(upToCount: chunk.length), bytes.count == chunk.length else {
                    throw APIError.invalidResponse
                }
                _ = try await withRetries {
                    try await send(token: token, method: "PUT", path: "/api/v1/content/uploads/\(session.uploadId)/chunks/\(chunk.index)", body: bytes, contentType: "application/octet-stream")
                }
                done += chunk.length
                progress?(Double(done) / Double(max(size, 1)))
            }
        }

        try await sendChunks(received: session.received)
        let completePath = "/api/v1/content/uploads/\(session.uploadId)/complete"
        do {
            return try await withRetries { try await send(token: token, method: "POST", path: completePath, json: Data("{}".utf8)) }
        } catch APIError.http(status: 409, body: let body) where body.contains("upload_incomplete") {
            let status = try JSONDecoder().decode(
                UploadSessionView.self,
                from: try await withRetries { try await send(token: token, method: "GET", path: "/api/v1/content/uploads/\(session.uploadId)") }
            )
            try await sendChunks(received: status.received)
            return try await withRetries { try await send(token: token, method: "POST", path: completePath, json: Data("{}".utf8)) }
        }
    }

    /// One bearer request; a non-2xx is thrown as `APIError.http`, a transport failure as status 0.
    private static func send(token: String, method: String, path: String, json: Data? = nil, body: Data? = nil, contentType: String? = nil) async throws -> Data {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = json
        }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        let data: Data
        let response: URLResponse
        do {
            if let body {
                (data, response) = try await URLSession.shared.upload(for: request, from: body)
            } else {
                (data, response) = try await URLSession.shared.data(for: request)
            }
        } catch {
            throw APIError.http(status: 0, body: String(describing: error))
        }
        try throwIfNotOK(response, data: data)
        return data
    }

    private static func withRetries(_ operation: () async throws -> Data) async throws -> Data {
        var attempt = 1
        while true {
            do {
                return try await operation()
            } catch APIError.http(let status, let body) {
                guard attempt < ChunkedUpload.maxAttempts, ChunkedUpload.isRetryable(status: status) else {
                    throw APIError.http(status: status, body: body)
                }
                try await Task.sleep(nanoseconds: UInt64(ChunkedUpload.retryDelaySeconds(attempt: attempt) * 1_000_000_000))
                attempt += 1
            }
        }
    }

    /// QA-only — used by the ShareSheetPreview target (never the real container app, which signs
    /// in through its WKWebView, not a direct API call) to get a real session without any UI
    /// interaction, so the preview can mint a real app token against a real local API.
    static func login(username: String, password: String) async throws -> (cookie: String, csrfToken: String) {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/auth/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["username": username, "password": password])

        let (data, response) = try await URLSession.shared.data(for: request)
        try throwIfNotOK(response, data: data)
        guard let http = response as? HTTPURLResponse,
              let setCookie = http.value(forHTTPHeaderField: "Set-Cookie"),
              let sessionPart = setCookie.split(separator: ";").first
        else {
            throw APIError.invalidResponse
        }
        struct LoginResponse: Decodable { var csrfToken: String }
        let csrfToken = try JSONDecoder().decode(LoginResponse.self, from: data).csrfToken
        return (String(sessionPart), csrfToken)
    }

    /// `POST /me/app-tokens` needs a real signed-in session (cookie + CSRF), unlike the two
    /// routes above — minted by the container app right after the user signs in in its
    /// WKWebView, never by the extension.
    static func mintAppToken(sessionCookie: String, csrfToken: String, deviceName: String) async throws -> KeychainStore.DeviceToken {
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/me/app-tokens"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(csrfToken, forHTTPHeaderField: "X-CSRF-Token")
        request.setValue(sessionCookie, forHTTPHeaderField: "Cookie")
        request.httpBody = try JSONEncoder().encode(["deviceName": deviceName])

        let (data, response) = try await URLSession.shared.data(for: request)
        try throwIfNotOK(response, data: data)

        struct MintResponse: Decodable { var id: String; var token: String; var deviceName: String }
        let minted = try JSONDecoder().decode(MintResponse.self, from: data)
        return KeychainStore.DeviceToken(id: minted.id, token: minted.token, deviceName: minted.deviceName)
    }

    private static func throwIfNotOK(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw APIError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
    }
}
