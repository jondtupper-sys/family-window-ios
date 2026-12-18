import Foundation
import OSLog

/// Readable over SSH with no device interaction:
///   xcrun simctl spawn booted log stream --level debug --predicate 'subsystem == "uk.co.tuppernet.familywindow.share"'
/// (swap `simctl spawn booted` for Console.app, same predicate, against a real device.)
/// Own subsystem, distinct from the container app's WebDiagnostics (uk.co.tuppernet.familywindow)
/// — the extension is a separate process and crashes/issues there should be filterable on their own.
enum ShareDiagnostics {
    static let log = Logger(subsystem: "uk.co.tuppernet.familywindow.share", category: "share-extension")
}
