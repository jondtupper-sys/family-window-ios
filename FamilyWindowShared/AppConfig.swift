import Foundation

/// Everything the container app and the Share Extension both need to agree on.
/// Real secrets (the per-device upload token) never live here — only identifiers
/// and the API base URL, which is itself overridable for local/simulator testing
/// without touching any committed default.
enum AppConfig {
    /// Must match the App Group capability added to both targets in the developer
    /// portal/Xcode (see project.yml and the README's "Jon must do by hand" list).
    static let appGroupID = "group.uk.co.tuppernet.familywindow"

    /// Keychain access group shared between the app and the Share Extension.
    /// `$(AppIdentifierPrefix)` resolves to the team ID at build time — Xcode
    /// requires the literal placeholder in the entitlements file, not a hardcoded
    /// team ID, so this constant is only used for documentation/debug logging.
    static let keychainAccessGroupSuffix = "uk.co.tuppernet.familywindow"

    static let productionBaseURL = URL(string: "https://family.tuppernet.co.uk")!

    private static let overrideDefaultsKey = "fw.apiBaseURLOverride"

    private static var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    /// The API base URL in effect right now. Defaults to production; a debug/simulator
    /// build can point this at a local server (e.g. http://127.0.0.1:8580) via
    /// `setBaseURLOverride`, which persists the choice in the shared App Group
    /// container so the Share Extension picks up the same override the container
    /// app set.
    /// Release (TestFlight/App Store) always uses production: the override is a Debug/Simulator
    /// testing aid only, and a stale one left in the App Group by an earlier debug install must
    /// never point a shipped build somewhere else.
    static var baseURL: URL {
        #if DEBUG
        if let raw = sharedDefaults?.string(forKey: overrideDefaultsKey), let url = URL(string: raw) {
            return url
        }
        #endif
        return productionBaseURL
    }

    static func setBaseURLOverride(_ url: URL?) {
        guard let defaults = sharedDefaults else { return }
        if let url {
            defaults.set(url.absoluteString, forKey: overrideDefaultsKey)
        } else {
            defaults.removeObject(forKey: overrideDefaultsKey)
        }
    }
}
