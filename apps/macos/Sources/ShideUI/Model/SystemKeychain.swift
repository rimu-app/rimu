import Foundation
import Security

/// Reads generic passwords from the macOS Keychain.
public enum SystemKeychain {
    /// Look up a generic password item. May block or prompt; call off the main thread.
    ///
    /// - Parameters:
    ///   - service: The item's service attribute.
    ///   - account: The item's account attribute.
    /// - Returns: The password as UTF-8 text, or `nil` when absent or unreadable.
    @Sendable
    public static func genericPassword(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status: OSStatus = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
