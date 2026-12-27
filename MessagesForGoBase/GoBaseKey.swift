import CryptoKit
import Foundation
import Security

/// The encryption key the user pastes from the gear on its card in GoBase ("gobase-key-1:…"), kept only in this
/// Mac's keychain. Sealing and opening follow GoBase's published card
/// encryption (HPKE).
enum GoBaseKey {
    static let prefix = "gobase-key-1:"
    private static let service = "ai.take66.gobase.messages.GoBaseKey"
    // The modern (data protection) keychain: no password prompts, ever. The item goes in the app's own access group
    // (the first `keychain-access-groups` entry in the entitlements; no group is named here, because the App ID prefix
    // in the signing profile decides it).
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: MessagesModule.moduleID, kSecUseDataProtectionKeychain as String: true]
    }
    /// Builds 1–29 kept the key in the login keychain, where another copy of the app gets a password prompt.
    private static var legacyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: MessagesModule.moduleID]
    }

    private static let lock = NSLock()
    private static var loaded = false
    private static var cached: String?
    private static var lastReadDefinite = false
    /// An old key this copy may not read without a password prompt: the user connects again from GoBase instead.
    private(set) static var legacyUnreadable = false
    /// macOS's result codes from the last Keychain calls (numbers only, never the key), for the Activity Log.
    private(set) static var lastStatus = ""

    enum Lookup: Equatable {
        case key(String)
        case none
        /// The Keychain couldn't answer: there may be a key.
        case unavailable

        var key: String? {
            if case .key(let key) = self { return key }
            return nil
        }
    }

    /// The saved key, or nil without one or when the Keychain couldn't answer (`lookup` tells these apart).
    static func read() -> String? { lookup().key }

    /// Read from the Keychain once per launch, then kept in memory (save and delete keep it current).
    static func lookup() -> Lookup {
        lock.lock(); defer { lock.unlock() }
        if !loaded {
            cached = readStored()
            // Only a definite answer is kept; an error (Keychain not ready yet) is tried again on the next read.
            loaded = cached != nil || lastReadDefinite
        }
        if let cached { return .key(cached) }
        return loaded ? .none : .unavailable
    }

    private static func readStored() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        lastStatus = "read \(status)"
        lastReadDefinite = status == errSecSuccess || status == errSecItemNotFound
        if status == errSecSuccess, let data = result as? Data {
            return String(data: data, encoding: .utf8)
        }
        guard status == errSecItemNotFound else { return nil }
        return migrateLegacy()
    }

    /// Moves a key from the login keychain into the modern one, never showing a prompt: if macOS would ask, the old key
    /// is left alone and the user connects again from GoBase.
    private static func migrateLegacy() -> String? {
        var q = legacyQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip
        var result: AnyObject?
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        lastStatus += ", old \(status)"
        guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            legacyUnreadable = status != errSecItemNotFound
            return nil
        }
        if store(key) { SecItemDelete(legacyQuery as CFDictionary) }
        return key
    }

    static func save(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        lastStatus = ""
        guard store(key) else { return false }
        cached = key
        loaded = true
        legacyUnreadable = false
        return true
    }

    private static func store(_ key: String) -> Bool {
        let data = Data(key.utf8)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "Messages for GoBase: GoBase encryption key"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        lastStatus += (lastStatus.isEmpty ? "" : ", ") + "save \(status)"
        return status == errSecSuccess
    }

    /// Deletes the key, and any copy left in the login keychain by builds before 30. Returns false when a key may still
    /// be there (the result codes are in `lastStatus`); the cache then reads the Keychain again next time.
    @discardableResult
    static func delete() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let current = SecItemDelete(query as CFDictionary)
        var legacy = legacyQuery
        legacy[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip
        SecKeychainSetUserInteractionAllowed(false)
        let old = SecItemDelete(legacy as CFDictionary)
        SecKeychainSetUserInteractionAllowed(true)
        lastStatus = "delete \(current), old \(old)"
        let ok = [errSecSuccess, errSecItemNotFound].contains(current) && [errSecSuccess, errSecItemNotFound].contains(old)
        cached = nil
        loaded = ok
        return ok
    }

    /// The key's bytes: GoBase's public key (32), the shared bytes (32), then the module id.
    private static func raw(_ key: String) -> Data? {
        guard key.hasPrefix(prefix) else { return nil }
        var b64 = String(key.dropFirst(prefix.count)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let raw = Data(base64Encoded: b64), raw.count > 64 else { return nil }
        return raw
    }

    static func moduleID(in key: String) -> String? {
        raw(key).flatMap { String(data: $0.dropFirst(64), encoding: .utf8) }
    }

    /// Seals module JSON for GoBase (HPKE, PSK mode).
    static func seal(_ moduleJSON: Data, pastedKey: String) throws -> Data {
        guard let raw = raw(pastedKey), let moduleID = String(data: raw.dropFirst(64), encoding: .utf8) else {
            throw CocoaError(.coderInvalidValue)
        }
        let gobase = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw.prefix(32))
        var sender = try HPKE.Sender(recipientKey: gobase, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                     info: Data("GoBase module v1".utf8),
                                     presharedKey: SymmetricKey(data: raw.dropFirst(32).prefix(32)),
                                     presharedKeyIdentifier: Data(moduleID.utf8))
        let sealed = try sender.seal(moduleJSON, authenticating: Data(moduleID.utf8))
        let envelope: [String: Any] = ["schema": 2, "id": moduleID,
                                       "encrypted": ["v": 1, "enc": sender.encapsulatedKey.base64EncodedString(),
                                                     "ct": sealed.base64EncodedString()]]
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    /// Opens GoBase's encrypted status file with the same key.
    static func openStatus(_ statusFile: Data, pastedKey: String) throws -> Data {
        guard let raw = raw(pastedKey),
              let root = try JSONSerialization.jsonObject(with: statusFile) as? [String: Any],
              let box = (root["encrypted"] as? [String: Any])?["box"] as? String,
              let combined = Data(base64Encoded: box) else { throw CocoaError(.coderInvalidValue) }
        let moduleID = Data(raw.dropFirst(64))
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: raw.dropFirst(32).prefix(32)),
                                         info: Data("GoBase status v1".utf8), outputByteCount: 32)
        return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: combined), using: key, authenticating: moduleID)
    }
}
