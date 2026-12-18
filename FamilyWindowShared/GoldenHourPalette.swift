import SwiftUI
import UIKit

/// The "Golden Hour" design system, ported 1:1 from apps/web/src/styles.css's `:root` /
/// `@media (prefers-color-scheme: dark)` token blocks — same hex values, same semantic names,
/// so the Share Extension reads as part of the same app in both light and dark mode. Every
/// colour here is a `UIColor` with a dynamic provider, so it adapts automatically to the current
/// trait collection — no `@Environment(\.colorScheme)` plumbing needed anywhere that uses it.
enum GoldenHour {
    private static func hex(_ value: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? hex(dark) : hex(light)
        })
    }

    static let bg = adaptive(light: 0xF7F1E4, dark: 0x1C1712)
    static let ink = adaptive(light: 0x2F2620, dark: 0xF3ECE0)
    static let accent = adaptive(light: 0xB5591F, dark: 0xE2884F)
    static let accentDark = adaptive(light: 0x93481C, dark: 0xF0A877)
    static let card = adaptive(light: 0xFFFAF3, dark: 0x262019)
    static let surface2 = adaptive(light: 0xFDEEDA, dark: 0x2E2416)
    static let muted = adaptive(light: 0x756753, dark: 0xBAAC97)
    static let danger = adaptive(light: 0xA33A3A, dark: 0xE08585)
    static let border = adaptive(light: 0xE9DCC5, dark: 0x3C3024)
    /// Text/icon colour for a filled `accent` background — white in light mode, the dark `bg`
    /// itself in dark mode (exactly styles.css's own comment: that reads 6.3-9:1 there, white
    /// does not).
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x1C1712)

    /// `--avatar-c0`..`--avatar-c5`, in order — index via `avatarColorIndex(for:)`.
    static let avatarPalette: [Color] = [
        adaptive(light: 0xB5591F, dark: 0xE2884F),
        adaptive(light: 0x74815A, dark: 0x9FAE7C),
        adaptive(light: 0x4F6D7A, dark: 0x6F99AA),
        adaptive(light: 0xA8577A, dark: 0xCF87AD),
        adaptive(light: 0xBB8A2E, dark: 0xE0B85C),
        adaptive(light: 0x6B5B95, dark: 0xA594D1),
    ]

    /// Same hash as apps/web/src/lib/avatarColor.ts's `avatarColorClass` — `seed` should already
    /// be trimmed/lowercased by the caller, same as the web app's own `person.name.trim()
    /// .toLowerCase()` call site. Iterates UTF-16 code units to match JS's `charCodeAt`.
    static func avatarColorIndex(seed: String) -> Int {
        var hash: UInt32 = 0
        for unit in seed.utf16 {
            hash = hash &* 31 &+ UInt32(unit)
        }
        return Int(hash % 6)
    }

    static func avatarColor(forNameSeed name: String) -> Color {
        avatarPalette[avatarColorIndex(seed: name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())]
    }
}
