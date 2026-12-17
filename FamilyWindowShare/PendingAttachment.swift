import CoreLocation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One photo/video handed to the Share Extension by the Photos app, copied into the
/// extension's own temporary directory (the URL `loadFileRepresentation` hands back is only
/// valid inside its own completion handler) along with whatever EXIF date/GPS it carries —
/// "Read EXIF date/GPS on-device and send them the same way the web app does" (brief), mirroring
/// apps/web/src/screens/wizard/readPhotoExif.ts: day-precision only, straight from
/// `DateTimeOriginal`, never invented when absent; the GPS coordinate is only ever turned into a
/// *suggested* place name (reverse-geocoded, shown for the family member to confirm or clear in
/// the sheet) — never sent silently, matching ContentMeta's own "never set without the family
/// member's confirmation" rule for `place`.
struct PendingAttachment: Identifiable {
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
            return nil
        }

        guard let sourceURL = await loadFileURL(from: provider, typeId: typeId) else { return nil }

        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(sourceURL.pathExtension.isEmpty ? (isVideo ? "mov" : "jpg") : sourceURL.pathExtension)
        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
        } catch {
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

    private static func loadFileURL(from provider: NSItemProvider, typeId: String) async -> URL? {
        await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            provider.loadFileRepresentation(forTypeIdentifier: typeId) { url, _ in
                continuation.resume(returning: url)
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
