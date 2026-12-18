import Foundation
import OSLog

/// Sends LaunchPhaseLog's ring buffer to `POST /api/v1/app-diagnostics` (brief: "get REAL-DEVICE
/// EVIDENCE instead of guessing" — three brown-screen reports, none reproducible in the
/// Simulator). The server stores nothing; it writes one greppable INFO line per upload
/// (`journalctl -u fw-api -o cat | grep fw-app-diag`). No cookies, tokens or personal data are
/// ever in the payload — phase names, millisecond timings, NSError domains/codes and JS error
/// text only.
///
/// Sent ~20s after every cold launch, and again whenever the render watchdog acts (each distinct
/// reason at most once per launch, so a stuck launch can't flood the server's rate limit).
@MainActor
enum LaunchDiagnosticsUploader {
    nonisolated private static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "diagnostics-upload")
    private static var sentReasons = Set<String>()
    private static var coldLaunchScheduled = false
    private static let maxUploadsPerLaunch = 8

    /// Its own ephemeral session: no cookies, no cache, and a short timeout — a diagnostics upload
    /// must never queue behind (or interfere with) the web view's own networking.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    static func scheduleColdLaunchUpload(after seconds: TimeInterval = 20) {
        guard !coldLaunchScheduled else { return }
        coldLaunchScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            send(reason: "cold-launch-20s")
        }
    }

    static func send(reason: String) {
        guard !sentReasons.contains(reason), sentReasons.count < maxUploadsPerLaunch else { return }
        sentReasons.insert(reason)
        LaunchPhaseLog.mark("diag-upload", reason)
        guard let body = LaunchPhaseLog.uploadPayload(reason: reason) else { return }
        var request = URLRequest(url: AppConfig.baseURL.appendingPathComponent("/api/v1/app-diagnostics"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let bytes = body.count
        session.dataTask(with: request) { _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let error {
                log.error("diagnostics upload (\(reason, privacy: .public), \(bytes)B) failed: \(error.localizedDescription, privacy: .public)")
            } else {
                log.notice("diagnostics upload (\(reason, privacy: .public), \(bytes)B) -> HTTP \(status)")
            }
        }.resume()
    }
}
