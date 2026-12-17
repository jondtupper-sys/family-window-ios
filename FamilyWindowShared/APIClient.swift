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

/// Talks to the two bearer-token-scoped endpoints the Share Extension uses
/// (`apps/api/src/routes/appUpload.ts`): `POST /api/v1/content` and
/// `GET /api/v1/content/known-people`. No cookies, no CSRF — a plain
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
