import Foundation
import Security

/// A tiny wrapper around the Keychain Services C API, scoped to exactly one
/// item: the per-device app token minted by `POST /api/v1/me/app-tokens`
/// (brief: "store it in the Keychain under a shared App Group / keychain
/// access group, so the extension can read it"). Uses `kSecAttrAccessGroup`
/// so the Share Extension (a separate process, separate sandbox) can read
/// and delete the exact same item the container app wrote — that entitlement
/// is what makes this actually shared, not just two copies of the same code.
enum KeychainStore {
    private static let service = "uk.co.tuppernet.familywindow.apptoken"
    private static let account = "shareExtensionUploadToken"

    /// `nil` in the iOS Simulator before Xcode 15 ignored access groups without
    /// an App Group entitlement attached to the running target; real device and
    /// modern Simulator builds both honour it once the entitlement is present.
    private static var accessGroup: String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String, !prefix.isEmpty else {
            return nil
        }
        return prefix + AppConfig.keychainAccessGroupSuffix
    }

    private static func baseQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    struct DeviceToken: Codable {
        var id: String
        var token: String
        var deviceName: String
    }

    static func save(_ token: DeviceToken) {
        guard let data = try? JSONEncoder().encode(token) else { return }
        var query = baseQuery()
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load() -> DeviceToken? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(DeviceToken.self, from: data)
    }

    static func clear() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
