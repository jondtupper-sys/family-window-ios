import Foundation
import OSLog
import UIKit

/// A tiny in-memory ring buffer of (phase, elapsed-since-launch, detail) entries — brief, after a
/// real "sits on the brown background for ages" report with no way to see what was actually slow:
/// "Instrument with os_log timestamps for each phase (launch, webview created, provisional nav,
/// commit, finish, rendered, splash hidden), and keep them in a ring buffer viewable in a hidden
/// debug screen".
///
/// Every mark is also os_logged immediately — readable live over SSH via
///   xcrun simctl spawn booted log stream --predicate 'subsystem == "uk.co.tuppernet.familywindow" AND category == "launch-phase"'
/// — but the ring buffer is what matters for a report *after the fact*: nobody has a log stream
/// attached to Jon's phone when a slow cold launch happens. RootView's long-press debug sheet
/// reads it, and LaunchDiagnosticsUploader POSTs it to the server (`uploadPayload`) ~20s after
/// every cold launch and whenever the render watchdog acts — the real-device evidence the
/// Simulator could never give.
@MainActor
enum LaunchPhaseLog {
    static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "launch-phase")

    struct Entry {
        let phase: String
        let elapsedMs: Int
        let detail: String?
    }

    /// Touched (and so initialised) as early as `FamilyWindowApp.init()` can manage — the
    /// closest this can get to the real process-launch moment without a pre-main hook.
    private static let launchTime = Date()
    /// One id per process launch, so several uploads from the same launch (20s + watchdog) can be
    /// lined up in the server log.
    static let launchId = UUID().uuidString.prefix(8).lowercased()
    /// Plain UserDefaults.standard (not the App Group suite) — deliberately nothing that could
    /// itself be slow on a first launch. Read once; the flag is written straight after.
    static let firstLaunchAfterInstall: Bool = {
        let key = "fw.hasLaunchedBefore"
        let first = !UserDefaults.standard.bool(forKey: key)
        if first { UserDefaults.standard.set(true, forKey: key) }
        return first
    }()

    private static let capacity = 150
    private(set) static var entries: [Entry] = []

    static var elapsedMs: Int { Int(Date().timeIntervalSince(launchTime) * 1000) }

    static func mark(_ rawPhase: String, _ rawDetail: String? = nil) {
        let ms = elapsedMs
        // Everything here can be uploaded (uploadPayload): never let a credential-shaped string through.
        let phase = DiagnosticsRedaction.scrub(rawPhase)
        let detail = rawDetail.map(DiagnosticsRedaction.scrub)
        let trimmed = detail.map { $0.count > 300 ? String($0.prefix(300)) + "…" : $0 }
        entries.append(Entry(phase: phase, elapsedMs: ms, detail: trimmed))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        if let trimmed {
            log.notice("[\(ms, privacy: .public)ms] \(phase, privacy: .public) \(trimmed, privacy: .public)")
        } else {
            log.notice("[\(ms, privacy: .public)ms] \(phase, privacy: .public)")
        }
    }

    static func summaryText() -> String {
        guard !entries.isEmpty else { return "No launch phases recorded yet." }
        let header = "launch \(launchId)\(firstLaunchAfterInstall ? " (first after install)" : "")\n"
        return header + entries.map { entry in
            String(format: "%6dms  %@", entry.elapsedMs, entry.phase) + (entry.detail.map { "  \($0)" } ?? "")
        }.joined(separator: "\n")
    }

    /// The JSON body for `POST /api/v1/app-diagnostics` (apps/api/src/routes/appDiagnostics.ts).
    /// Kept under the server's 16KB cap by dropping the *oldest* entries first — but never the
    /// first few (app-init/webview creation), which anchor the timeline.
    static func uploadPayload(reason: String, maxBytes: Int = 15_000) -> Data? {
        let info = Bundle.main.infoDictionary
        var kept = entries
        while true {
            let body: [String: Any] = [
                "launchId": String(launchId),
                "reason": reason,
                "appVersion": info?["CFBundleShortVersionString"] as? String ?? "?",
                "build": info?["CFBundleVersion"] as? String ?? "?",
                "os": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
                "model": deviceModelIdentifier(),
                "firstLaunchAfterInstall": firstLaunchAfterInstall,
                "launchedAt": ISO8601DateFormatter().string(from: launchTime),
                "elapsedMs": elapsedMs,
                "entries": kept.map { entry -> [String: Any] in
                    var item: [String: Any] = ["ms": entry.elapsedMs, "phase": entry.phase]
                    if let detail = entry.detail { item["detail"] = detail }
                    return item
                },
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
            if data.count <= maxBytes || kept.count <= 8 { return data }
            kept.remove(at: 6)
        }
    }

    /// e.g. "iPhone16,1" — the real hardware model, not the user's device name (which is personal).
    private static func deviceModelIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }
}
