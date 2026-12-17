import Foundation

/// Mirrors the discriminated union `EventDate` in packages/shared/src/caption.ts
/// exactly — `{ precision: 'none' }` or `{ precision: 'day'|'month'|'year', ... }`.
/// Day-precision only, straight from EXIF `DateTimeOriginal` — never invented,
/// same rule the web app's readPhotoExif.ts follows.
enum EventDate: Encodable {
    case none
    case day(year: Int, month: Int, day: Int)

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try container.encode("none", forKey: .precision)
        case let .day(year, month, day):
            try container.encode("day", forKey: .precision)
            try container.encode(year, forKey: .year)
            try container.encode(month, forKey: .month)
            try container.encode(day, forKey: .day)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case precision, year, month, day
    }
}
