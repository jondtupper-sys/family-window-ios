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
    /// Native passkey sign-in's own remembered credential id (NativePasskeyAuth.swift) — separate
    /// item, separate account, same service+access-group. Not the web app's own remembered-
    /// passkey flag (that lives in the WKWebView's localStorage, a different storage domain
    /// entirely); this is purely so a second native auto-sign-in attempt can narrow the
    /// platform's chooser straight to the one credential that worked last time, same
    /// optimisation `attemptDirectAutoFaceId` already does server-side for the web flow.
    private static let passkeyCredentialIdAccount = "nativePasskeyCredentialId"

    /// `nil` in the iOS Simulator before Xcode 15 ignored access groups without
    /// an App Group entitlement attached to the running target; real device and
    /// modern Simulator builds both honour it once the entitlement is present.
    private static var accessGroup: String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String, !prefix.isEmpty else {
            return nil
        }
        return prefix + AppConfig.keychainAccessGroupSuffix
    }

    private static func baseQuery(account: String) -> [String: Any] {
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
        var query = baseQuery(account: account)
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load() -> DeviceToken? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(DeviceToken.self, from: data)
    }

    static func clear() {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    static func saveRememberedPasskeyCredentialId(_ credentialId: String) {
        guard let data = credentialId.data(using: .utf8) else { return }
        var query = baseQuery(account: passkeyCredentialIdAccount)
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(query as CFDictionary, nil)
    }

    /// Native sign-in no longer narrows to a remembered credential (NativePasskeyAuth.run explains
    /// the stale-id bug); called once per launch so the dead item left by earlier builds — which
    /// survives deleting the app — is gone.
    static func clearRememberedPasskeyCredentialId() {
        SecItemDelete(baseQuery(account: passkeyCredentialIdAccount) as CFDictionary)
    }

    static func loadRememberedPasskeyCredentialId() -> String? {
        var query = baseQuery(account: passkeyCredentialIdAccount)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
