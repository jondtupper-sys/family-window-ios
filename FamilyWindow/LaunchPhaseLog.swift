import Foundation
import OSLog

/// A tiny in-memory ring buffer of (phase, elapsed-since-launch) pairs — brief, after a real
/// "sits on the brown background for ages" report with no way to see what was actually slow:
/// "Instrument with os_log timestamps for each phase (launch, webview created, provisional nav,
/// commit, finish, rendered, splash hidden), and keep them in a ring buffer viewable in a hidden
/// debug screen... Then Jon can send me the timings from his phone if it still happens."
///
/// Every mark is also os_logged immediately — readable live over SSH via
///   xcrun simctl spawn booted log stream --predicate 'subsystem == "uk.co.tuppernet.familywindow" AND category == "launch-phase"'
/// — but the ring buffer is what matters for a report *after the fact*: nobody has a log stream
/// already attached to Jon's phone when a slow cold launch happens, so RootView's long-press
/// debug sheet (below) reads straight from here instead.
@MainActor
enum LaunchPhaseLog {
    static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "launch-phase")

    /// Touched (and so initialised) as early as `FamilyWindowApp.init()` can manage — the
    /// closest this can get to the real process-launch moment without a pre-main hook.
    private static let launchTime = Date()
    private static let capacity = 50
    private(set) static var entries: [(phase: String, elapsedMs: Int)] = []

    static func mark(_ phase: String) {
        let elapsedMs = Int(Date().timeIntervalSince(launchTime) * 1000)
        entries.append((phase: phase, elapsedMs: elapsedMs))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        log.notice("[\(elapsedMs, privacy: .public)ms] \(phase, privacy: .public)")
    }

    static func summaryText() -> String {
        guard !entries.isEmpty else { return "No launch phases recorded yet." }
        return entries.map { String(format: "%6dms  %@", $0.elapsedMs, $0.phase) }.joined(separator: "\n")
    }
}
