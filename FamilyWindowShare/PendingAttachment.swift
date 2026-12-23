import AVFoundation
import Foundation
import OSLog
import UniformTypeIdentifiers

/// One photo/video handed to the Share Extension by the Photos app, copied into the
/// extension's own temporary directory via `ItemProviderFileCopy` (shared with the native photo
/// picker — see that file's own header for the completion-handler-timing bug it fixes), along
/// with whatever EXIF date/GPS it carries via `PhotoExif` — "Read EXIF date/GPS on-device and
/// send them the same way the web app does" (brief), mirroring
/// apps/web/src/screens/wizard/readPhotoExif.ts: day-precision only, straight from
/// `DateTimeOriginal`, never invented when absent; the GPS coordinate is only ever turned into a
/// *suggested* place name (reverse-geocoded, shown for the family member to confirm or clear in
/// the sheet) — never sent silently, matching ContentMeta's own "never set without the family
/// member's confirmation" rule for `place`.
struct PendingAttachment: Identifiable {
    static let log = Logger(subsystem: "uk.co.tuppernet.familywindow.share", category: "attachments")

    let id = UUID()
    var fileURL: URL
    var filename: String
    var mimeType: String
    var isVideo: Bool
    /// Videos only: the clip's length from the file itself (`AVURLAsset`), for the frame's
    /// 3-minute limit (`ShareVideoLimit`). Nil for photos, or when it can't be read.
    var durationSeconds: Double? = nil
    var suggestedEventDate: EventDate
    var suggestedPlace: String

    static func load(from provider: NSItemProvider) async -> PendingAttachment? {
        guard let (typeId, isVideo) = ItemProviderFileCopy.imageOrMovieType(for: provider) else {
            log.error("no image/movie type identifier on this NSItemProvider: \(provider.registeredTypeIdentifiers, privacy: .public)")
            return nil
        }

        guard let destURL = await ItemProviderFileCopy.copy(from: provider, typeId: typeId, isVideo: isVideo) else {
            return nil
        }

        let mimeType = UTType(filenameExtension: destURL.pathExtension)?.preferredMIMEType ?? (isVideo ? "video/quicktime" : "image/jpeg")

        var eventDate = EventDate.none
        var place = ""
        var durationSeconds: Double?
        if isVideo {
            durationSeconds = await videoDuration(at: destURL)
        } else {
            let exif = PhotoExif.read(at: destURL)
            eventDate = exif.eventDate
            if let lat = exif.lat, let lon = exif.lon {
                place = (await PhotoExif.reverseGeocode(lat: lat, lon: lon)) ?? ""
            }
        }

        return PendingAttachment(
            fileURL: destURL,
            filename: destURL.lastPathComponent,
            mimeType: mimeType,
            isVideo: isVideo,
            durationSeconds: durationSeconds,
            suggestedEventDate: eventDate,
            suggestedPlace: place
        )
    }

    /// Reads only the container's header (no decoding), so it's quick even for a long clip.
    private static func videoDuration(at url: URL) async -> Double? {
        do {
            let seconds = try await AVURLAsset(url: url).load(.duration).seconds
            return seconds.isFinite && seconds > 0 ? seconds : nil
        } catch {
            log.error("couldn't read the video's duration: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
