import Foundation
import LocalAuthentication
import Security

enum Keychain {
    enum Lookup {
        case found(Data)
        case missing
        /// Anything else (phone still locked, cancelled Face ID…). Never treat this as "missing".
        case unavailable(OSStatus)
    }

    private static let service = "com.obaba.calculator.state"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read(_ account: String, context: LAContext? = nil) -> Lookup {
        var q = query(account)
        q[kSecReturnData as String] = true
        if let context { q[kSecUseAuthenticationContext as String] = context }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        switch status {
        case errSecSuccess: return (result as? Data).map(Lookup.found) ?? .unavailable(status)
        case errSecItemNotFound: return .missing
        default: return .unavailable(status)
        }
    }

    static func write(_ data: Data, account: String) throws {
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw VaultError.keychain(update) }
        var q = query(account)
        q[kSecValueData as String] = data
        // Not "this device only": an encrypted computer backup can then move the library to a new phone.
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    /// Stored so that iOS itself only hands it back after Face ID, and drops it if faces change.
    static func writeBiometric(_ data: Data, account: String) throws {
        delete(account)
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           .biometryCurrentSet, nil) else { throw VaultError.keychain(errSecParam) }
        var q = query(account)
        q[kSecValueData as String] = data
        q[kSecAttrAccessControl as String] = access
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    static func delete(_ account: String) { SecItemDelete(query(account) as CFDictionary) }
}
