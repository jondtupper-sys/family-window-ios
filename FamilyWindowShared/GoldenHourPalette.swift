import SwiftUI

/// The Share Extension's "Golden Hour" styling (brief: "terracotta/cream, a large legible
/// font") — sampled from the PWA's own icon (apps/web/public/icons/icon-512.png) so the
/// extension reads as part of the same app, not a bolted-on system sheet.
enum GoldenHour {
    static let terracotta = Color(red: 0xC9 / 255, green: 0x6F / 255, blue: 0x4A / 255)
    static let terracottaDark = Color(red: 0x9A / 255, green: 0x51 / 255, blue: 0x33 / 255)
    static let cream = Color(red: 0xFA / 255, green: 0xF0 / 255, blue: 0xE4 / 255)
    static let ink = Color(red: 0x3A / 255, green: 0x2A / 255, blue: 0x20 / 255)
}
