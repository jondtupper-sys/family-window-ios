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
///   - the key id (not secret) is ALSO kept in a second, plain item (`idAccount`,
///     AfterFirstUnlockThisDeviceOnly, no access control) in the same group, so the app can know a
///     key exists and tell the page its id without prompting. Real-device bug (ab60542): reading
///     the protected item's attributes with interactionNotAllowed returns
///     errSecInteractionNotAllowed on a real iPhone (the Simulator allowed it), so every launch
///     thought there was no key. See DeviceKeyPresence.
///
/// Every call here is synchronous Keychain work — callers keep it off the main thread.
enum DeviceSigninKeyStore {
    private static let service = "uk.co.tuppernet.familywindow.devicesignin"
    private static let account = "deviceSigninKey"
    private static let idAccount = "device-signin-key-id"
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

    private static func baseQuery(account: String = account) -> [String: Any] {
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
    /// Both OSStatus values go to the diagnostics (`key-store save=<> id=<>`). Success means both.
    struct SaveResult {
        var protectedStatus: OSStatus
        var idStatus: OSStatus
        var ok: Bool { protectedStatus == errSecSuccess && idStatus == errSecSuccess }
    }

    static func save(_ stored: StoredKey, context: LAContext? = nil) -> SaveResult {
        guard let data = try? JSONEncoder().encode(stored) else { return SaveResult(protectedStatus: errSecParam, idStatus: errSecParam) }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, &error
        ) else {
            return SaveResult(protectedStatus: errSecParam, idStatus: errSecParam)
        }
        delete()
        var query = baseQuery()
        query[kSecValueData as String] = data
        query[kSecAttrAccessControl as String] = access
        if let context { query[kSecUseAuthenticationContext as String] = context }
        let protectedStatus = SecItemAdd(query as CFDictionary, nil)
        guard protectedStatus == errSecSuccess else { return SaveResult(protectedStatus: protectedStatus, idStatus: errSecNotAvailable) }

        var idQuery = baseQuery(account: idAccount)
        idQuery[kSecValueData as String] = Data(stored.keyId.utf8)
        idQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let idStatus = SecItemAdd(idQuery as CFDictionary, nil)
        // A protected item nobody can find again is an orphan — remove it if its id didn't stick.
        if idStatus != errSecSuccess { SecItemDelete(baseQuery() as CFDictionary) }
        return SaveResult(protectedStatus: protectedStatus, idStatus: idStatus)
    }

    /// What `lookup()` found, with the raw statuses for the diagnostics.
    struct Lookup {
        var presence: DeviceKeyPresence
        var idStatus: OSStatus
        var protectedStatus: OSStatus
    }

    /// Never prompts. Reads the plain id item, and checks the protected item exists with a no-UI
    /// presence query (errSecInteractionNotAllowed there means "exists, needs Face ID"). Cleans up
    /// a protected item with no id (left by ab60542) or a stray id with no protected item.
    static func lookup() -> Lookup {
        var idQuery = baseQuery(account: idAccount)
        idQuery[kSecReturnData as String] = true
        idQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        var idResult: AnyObject?
        let idStatus = SecItemCopyMatching(idQuery as CFDictionary, &idResult)
        let keyId = (idResult as? Data).flatMap { String(data: $0, encoding: .utf8) }

        let context = LAContext()
        context.interactionNotAllowed = true
        var presenceQuery = baseQuery()
        presenceQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        presenceQuery[kSecUseAuthenticationContext as String] = context
        let protectedStatus = SecItemCopyMatching(presenceQuery as CFDictionary, nil)

        let presence = DeviceKeyPresence.decide(idStatus: idStatus, keyId: keyId, protectedStatus: protectedStatus)
        switch presence {
        case .present:
            break
        case .orphanDeleteProtected:
            delete()
        case .none:
            if idStatus == errSecSuccess { delete() } // stray id with nothing behind it
        }
        return Lookup(presence: presence, idStatus: idStatus, protectedStatus: protectedStatus)
    }

    /// The stored key's id, or nil — never prompts.
    static func storedKeyId() -> String? {
        if case .present(let keyId) = lookup().presence { return keyId }
        return nil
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

    /// Both items, always together.
    static func delete() {
        SecItemDelete(baseQuery() as CFDictionary)
        SecItemDelete(baseQuery(account: idAccount) as CFDictionary)
    }
}
