import Foundation
import Security

/// Legacy storage path (schema 1): the template itself was a `.userPresence` Keychain
/// item. Production never wrote one (no validated model existed), and `BiometricVault`
/// is now the only storage path. This type survives solely so "Delete profile" also
/// erases any item an internal build may have left behind. It never reads or writes.
enum LegacyTemplateKeychain {
    static let service = "dev.fnsh.notchako.direct.notchwho.template.v1"

    /// Deleting does not evaluate the item's access control, so no prompt appears.
    static func purge() throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecUseDataProtectionKeychain as String: true,
                                    kSecAttrSynchronizable as String: false]
        let status = SecItemDelete(query as CFDictionary)
        // Without the Data Protection entitlement this item can never have been written.
        guard status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement
        else { throw VaultError.keychain(status) }
    }
}
