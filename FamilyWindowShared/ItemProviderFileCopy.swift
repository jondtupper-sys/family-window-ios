import Foundation
import OSLog
import UniformTypeIdentifiers

/// `loadFileRepresentation`'s file URL is only valid *inside* its own completion handler
/// (Apple's documented contract) — copying it out must happen synchronously inside that handler,
/// never after `await`-ing a continuation that merely forwarded the bare URL (a real bug, found
/// and fixed in the Share Extension's upload path: the source could already be gone by the time
/// a later copy ran). Shared here so the native photo picker uses the exact same fix, not a
/// second copy of it that could quietly regress.
enum ItemProviderFileCopy {
    static let log = Logger(subsystem: "uk.co.tuppernet.familywindow", category: "item-provider-copy")

    /// Copies the first representation matching `typeId` into this process's own temporary
    /// directory. Returns nil (logged) on any failure — never a half-copied file.
    static func copy(from provider: NSItemProvider, typeId: String, isVideo: Bool) async -> URL? {
        await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            provider.loadFileRepresentation(forTypeIdentifier: typeId) { sourceURL, error in
                guard let sourceURL else {
                    log.error("loadFileRepresentation gave no URL: \(String(describing: error), privacy: .public)")
                    continuation.resume(returning: nil)
                    return
                }
                let destURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(sourceURL.pathExtension.isEmpty ? (isVideo ? "mov" : "jpg") : sourceURL.pathExtension)
                do {
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        try FileManager.default.removeItem(at: destURL)
                    }
                    try FileManager.default.copyItem(at: sourceURL, to: destURL)
                    continuation.resume(returning: destURL)
                } catch {
                    log.error("copyItem failed inside the completion handler: \(error.localizedDescription, privacy: .public)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// `(typeId, isVideo)` for whichever of image/movie this provider actually offers, or nil if
    /// neither — the one piece of type-sniffing both callers need identically.
    static func imageOrMovieType(for provider: NSItemProvider) -> (typeId: String, isVideo: Bool)? {
        let imageType = UTType.image.identifier
        let movieType = UTType.movie.identifier
        if provider.hasItemConformingToTypeIdentifier(imageType) {
            return (imageType, false)
        } else if provider.hasItemConformingToTypeIdentifier(movieType) {
            return (movieType, true)
        }
        return nil
    }
}
