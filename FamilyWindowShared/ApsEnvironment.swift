import Foundation

/// Which APNs environment this install's device token belongs to — sent with the token to
/// POST /api/v1/me/apns-tokens so the server pushes to the matching host (family-window
/// apps/api/src/push/apns.ts). A token is only valid on the host matching the `aps-environment`
/// the app was SIGNED with, so that's what this reads, not the build configuration:
///   - An Xcode Run, or any development/ad-hoc install, carries `embedded.mobileprovision`; its
///     Entitlements say `development` (-> sandbox) or `production`. This is exact even for an
///     unusual combination such as a Release build signed with a development profile, where
///     `#if DEBUG` would guess wrong.
///   - TestFlight and App Store installs have NO embedded profile (Apple strips it when it
///     re-signs) and are always production.
///   - The Simulator has no profile either, and its tokens are sandbox.
/// `#if DEBUG` remains only as the fallback for a profile that exists but can't be read. The
/// server also heals a wrong guess (BadDeviceToken -> tries the other host once).
enum ApsEnvironment {
    /// `profileData` = the raw embedded.mobileprovision (a CMS-signed blob with an XML plist
    /// inside), or nil when there isn't one.
    static func environment(profileData: Data?, isSimulator: Bool, isDebugBuild: Bool) -> String {
        if isSimulator { return "sandbox" }
        guard let profileData else { return "production" }
        guard let value = apsEntitlement(fromProfile: profileData) else { return isDebugBuild ? "sandbox" : "production" }
        return value == "production" ? "production" : "sandbox"
    }

    /// The `aps-environment` value from a provisioning profile, or nil if it can't be found.
    static func apsEntitlement(fromProfile data: Data) -> String? {
        // The plist sits inside the CMS envelope as plain XML; find it rather than parse CMS.
        guard let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>", range: start.upperBound ..< text.endIndex)
        else { return nil }
        let xml = Data(text[start.lowerBound ..< end.upperBound].utf8)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else { return nil }
        return entitlements["aps-environment"] as? String
    }
}

/// When the app must (re)send its push token: every time a NEW session appears in the cookie jar
/// (any sign-in — password + code, passkey, Face ID, invite). Signing out deletes the token on the
/// server (family-window routes/auth.ts /logout), and a phone handed to someone else must register
/// for THEM, so a token sent once per install is not enough. The first session seen at launch
/// counts too (cheap; the server just re-binds it to that session).
struct PushSessionTracker {
    private var lastSession: String?

    mutating func shouldResubmit(sessionValue: String?) -> Bool {
        guard let sessionValue, sessionValue != lastSession else { return false }
        lastSession = sessionValue
        return true
    }
}
