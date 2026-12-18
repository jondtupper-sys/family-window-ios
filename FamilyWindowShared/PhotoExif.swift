import CoreLocation
import Foundation
import ImageIO

/// Shared by the Share Extension (`PendingAttachment.swift`) and the native photo picker
/// (`NativePhotoPicker.swift`) — both read EXIF the same way, so this is one copy, not two
/// that could quietly drift apart. Day-precision date only, straight from `DateTimeOriginal`,
/// never invented when absent — mirroring apps/web/src/screens/wizard/readPhotoExif.ts.
enum PhotoExif {
    static func read(at url: URL) -> (eventDate: EventDate, lat: Double?, lon: Double?) {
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

    /// Reverse-geocoded *suggestion* only — never sent without being shown first, matching
    /// ContentMeta's own "never set `place` without the family member's confirmation" rule.
    static func reverseGeocode(lat: Double, lon: Double) async -> String? {
        let geocoder = CLGeocoder()
        let location = CLLocation(latitude: lat, longitude: lon)
        return await withCheckedContinuation { continuation in
            geocoder.reverseGeocodeLocation(location) { placemarks, _ in
                continuation.resume(returning: placemarks?.first?.locality ?? placemarks?.first?.name)
            }
        }
    }
}
