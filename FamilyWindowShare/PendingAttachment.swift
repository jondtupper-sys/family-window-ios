import CoreLocation
import Foundation
import ImageIO
import OSLog
import UniformTypeIdentifiers

/// One photo/video handed to the Share Extension by the Photos app, copied into the
/// extension's own temporary directory (the URL `loadFileRepresentation` hands back is only
/// valid inside its own completion handler — Apple's own documentation for it: "the file URL
/// ... is only valid for the duration of the completion handler"). A first version of this code
/// copied the file *after* `await`-ing a continuation that merely forwarded the URL out of that
/// handler, which only "worked" by the accident of timing — on a real device, under the Share
/// Extension's tighter scheduling/memory pressure, the source could already be gone by the time
/// the copy ran, silently failing the whole attachment (confirmed as a live bug: real-device
/// Send never reached the server at all). Fixed by copying synchronously, inside the completion
/// handler itself, before it's allowed to return — along with whatever EXIF date/GPS it
/// carries — "Read EXIF date/GPS on-device and send them the same way the web app does" (brief),
/// mirroring apps/web/src/screens/wizard/readPhotoExif.ts: day-precision only, straight from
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
    var suggestedEventDate: EventDate
    var suggestedPlace: String

    static func load(from provider: NSItemProvider) async -> PendingAttachment? {
        let imageType = UTType.image.identifier
        let movieType = UTType.movie.identifier
        let typeId: String
        let isVideo: Bool
        if provider.hasItemConformingToTypeIdentifier(imageType) {
            typeId = imageType
            isVideo = false
        } else if provider.hasItemConformingToTypeIdentifier(movieType) {
            typeId = movieType
            isVideo = true
        } else {
            log.error("no image/movie type identifier on this NSItemProvider: \(provider.registeredTypeIdentifiers, privacy: .public)")
            return nil
        }

        guard let destURL = await copyToOwnSandbox(from: provider, typeId: typeId, isVideo: isVideo) else {
            return nil
        }

        let mimeType = UTType(filenameExtension: destURL.pathExtension)?.preferredMIMEType ?? (isVideo ? "video/quicktime" : "image/jpeg")

        var eventDate = EventDate.none
        var place = ""
        if !isVideo {
            let (date, lat, lon) = Self.readPhotoExif(at: destURL)
            eventDate = date
            if let lat, let lon {
                place = (await reverseGeocode(lat: lat, lon: lon)) ?? ""
            }
        }

        return PendingAttachment(
            fileURL: destURL,
            filename: destURL.lastPathComponent,
            mimeType: mimeType,
            isVideo: isVideo,
            suggestedEventDate: eventDate,
            suggestedPlace: place
        )
    }

    /// The copy into our own temporary directory happens *inside* `loadFileRepresentation`'s
    /// completion handler — never after resuming a continuation with the bare URL — so it
    /// always runs while the source is still guaranteed to exist. Returns the destination URL on
    /// success, or nil (logged) on any failure, never a half-copied file.
    private static func copyToOwnSandbox(from provider: NSItemProvider, typeId: String, isVideo: Bool) async -> URL? {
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

    private static func readPhotoExif(at url: URL) -> (EventDate, Double?, Double?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return (.none, nil, nil)
        }

        var eventDate = EventDate.none
        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let dateString = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
           let parsed = parseExifDate(dateString)
        {
            eventDate = parsed
        }

        var lat: Double?
        var lon: Double?
        if let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any] {
            lat = gpsCoordinate(gps, refKey: kCGImagePropertyGPSLatitudeRef, valueKey: kCGImagePropertyGPSLatitude)
            lon = gpsCoordinate(gps, refKey: kCGImagePropertyGPSLongitudeRef, valueKey: kCGImagePropertyGPSLongitude)
        }
        return (eventDate, lat, lon)
    }

    /// EXIF's `DateTimeOriginal` is always "yyyy:MM:dd HH:mm:ss" (no timezone) — day precision
    /// only, exactly what the web app's readPhotoExif.ts keeps from the same field.
    private static func parseExifDate(_ raw: String) -> EventDate? {
        let parts = raw.split(separator: " ")
        guard let datePart = parts.first else { return nil }
        let comps = datePart.split(separator: ":").compactMap { Int($0) }
        guard comps.count == 3 else { return nil }
        return .day(year: comps[0], month: comps[1], day: comps[2])
    }

    private static func gpsCoordinate(_ gps: [CFString: Any], refKey: CFString, valueKey: CFString) -> Double? {
        guard var value = gps[valueKey] as? Double else { return nil }
        if let ref = gps[refKey] as? String, ref == "S" || ref == "W" { value = -value }
        return value
    }

    private static func reverseGeocode(lat: Double, lon: Double) async -> String? {
        let geocoder = CLGeocoder()
        let location = CLLocation(latitude: lat, longitude: lon)
        return await withCheckedContinuation { continuation in
            geocoder.reverseGeocodeLocation(location) { placemarks, _ in
                continuation.resume(returning: placemarks?.first?.locality ?? placemarks?.first?.name)
            }
        }
    }
}
