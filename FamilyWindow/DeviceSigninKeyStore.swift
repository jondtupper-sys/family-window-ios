import Foundation
import LocalAuthentication
import Security

/// The device sign-in key's Keychain item — "straight to Face ID" (DeviceSignIn.swift,
/// docs/security.md "Device sign-in keys" in ../family-window). One item, holding the JSON
/// `{keyId, key}` minted by `POST /api/v1/me/device-signin-keys`.
///
/// Deliberately NOT KeychainStore (the Share Extension's upload token):
///   - its own access group, `<TeamID>uk.co.tuppernet.familywindow.devicesignin`, which only the
///     container app's entitlements list (project.yml). The existing shared group,
///     `<TeamID>uk.co.tuppernet.familywindow`, is also the extension's, and is also the app's own
///     application-identifier group — an item left to the default group would be readable there;
///   - `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` + `.biometryCurrentSet`: never synced to
///     iCloud Keychain, never restored onto another phone, gone if the passcode is removed, and
///     unreadable for good if the set of enrolled faces changes (so a face added later can't use
///     a key minted before it);
///   - reading the *secret* needs Face ID; reading the item's *attributes* doesn't. The key id is
///     kept in `kSecAttrGeneric` so the app can tell the page which key this phone holds (for
///     sign-out revocation) and know a key exists, without ever prompting.
///
/// Every call here is synchronous Keychain work — callers keep it off the main thread.
enum DeviceSigninKeyStore {
    private static let service = "uk.co.tuppernet.familywindow.devicesignin"
    private static let account = "deviceSigninKey"
    private static let accessGroupSuffix = "uk.co.tuppernet.familywindow.devicesignin"

    struct StoredKey: Codable {
        var keyId: String
        var key: String
    }

    enum ReadResult {
        case key(StoredKey)
        /// The face matched but the item couldn't be read (typically: Face ID enrolment changed
        /// since it was stored). `status` is the OSStatus, for the diagnostics.
        case unreadable(status: OSStatus)
        case notFound
    }

    private static var accessGroup: String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String, !prefix.isEmpty else {
            return nil
        }
        return prefix + accessGroupSuffix
    }

    private static func baseQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    /// Replaces any existing item. Returns the OSStatus (errSecSuccess on success) — fails, for
    /// instance, with no passcode set, which is why the caller checks Face ID is usable first and
    /// revokes the just-minted server key if this fails anyway.
    /// `context`: the LAContext that just passed Face ID for the "turn on Face ID" ask
    /// (DeviceSignIn.mint), so storing never needs a second prompt.
    static func save(_ stored: StoredKey, context: LAContext? = nil) -> OSStatus {
        guard let data = try? JSONEncoder().encode(stored) else { return errSecParam }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, &error
        ) else {
            return errSecParam
        }
        SecItemDelete(baseQuery() as CFDictionary)
        var query = baseQuery()
        query[kSecValueData as String] = data
        query[kSecAttrAccessControl as String] = access
        query[kSecAttrGeneric as String] = Data(stored.keyId.utf8)
        if let context { query[kSecUseAuthenticationContext as String] = context }
        return SecItemAdd(query as CFDictionary, nil)
    }

    /// The stored key's id, read from its attributes only — never prompts. nil = no key.
    static func storedKeyId() -> String? {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = baseQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let attributes = result as? [String: Any],
              let generic = attributes[kSecAttrGeneric as String] as? Data
        else { return nil }
        return String(data: generic, encoding: .utf8)
    }

    /// Reads the secret using a context that has ALREADY passed Face ID (DeviceSignIn evaluates it
    /// first, to get a real LAError code for the diagnostics) — so this doesn't prompt a second time.
    static func read(using evaluatedContext: LAContext) -> ReadResult {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = evaluatedContext
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .notFound }
        guard status == errSecSuccess, let data = result as? Data,
              let stored = try? JSONDecoder().decode(StoredKey.self, from: data)
        else {
            return .unreadable(status: status)
        }
        return .key(stored)
    }

    static func delete() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
