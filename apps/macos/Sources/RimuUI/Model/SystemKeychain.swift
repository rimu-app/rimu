import Foundation
import Security

/// Reads and writes generic secrets in the macOS Keychain.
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

    /// A Keychain item that could not be read, carrying only the status code.
    public struct ReadError: Error, Equatable {
        /// The `OSStatus`.
        public let status: OSStatus
    }

    /// Look up a generic password item, telling "there is none" from "it
    /// could not be read" (the Keychain is locked, access was refused).
    /// May block or prompt; call off the main thread.
    ///
    /// - Parameters:
    ///   - service: The item's service attribute.
    ///   - account: The item's account attribute.
    /// - Returns: The password as UTF-8 text, or `nil` when there is no such item.
    /// - Throws: `ReadError` for any other outcome, an item that is not text included.
    @Sendable
    public static func genericPasswordIfPresent(service: String, account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status: OSStatus = SecItemCopyMatching(query as CFDictionary, &item)
        return try password(status: status, item: item)
    }

    /// What a lookup's outcome means.
    ///
    /// - Parameters:
    ///   - status: The status `SecItemCopyMatching` returned.
    ///   - item: What it found.
    /// - Returns: The password, or `nil` for `errSecItemNotFound`.
    /// - Throws: `ReadError` for any other failure and for data that is not UTF-8 text.
    static func password(status: OSStatus, item: CFTypeRef?) throws -> String? {
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
            throw ReadError(status: status)
        }
        return text
    }

    /// The account names of every generic password item of a service. Asks
    /// for attributes only, so it never prompts.
    ///
    /// - Parameter service: The items' service attribute.
    /// - Returns: The account names; empty when there are none or the query fails.
    @Sendable
    public static func genericPasswordAccounts(service: String) -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status: OSStatus = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            return []
        }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    /// A Keychain failure, carrying only the status code (never the password).
    public struct WriteError: LocalizedError, Equatable {
        /// The `OSStatus`.
        public let status: OSStatus

        /// The Security framework's text for the status.
        var reason: String {
            (SecCopyErrorMessageString(status, nil) as String?) ?? "status \(status)"
        }

        /// A short description from the Security framework.
        public var errorDescription: String? {
            "The Keychain refused to save the sign-in (\(reason))."
        }
    }

    /// Add a generic password item, or update it if it exists. May block or
    /// prompt; call off the main thread.
    ///
    /// - Parameters:
    ///   - service: The item's service attribute.
    ///   - account: The item's account attribute.
    ///   - password: The password.
    /// - Throws: `WriteError` with the Security status.
    @Sendable
    public static func setGenericPassword(service: String, account: String, password: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let data: Data = Data(password.utf8)
        let update: OSStatus = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess {
            return
        }
        guard update == errSecItemNotFound else {
            throw WriteError(status: update)
        }
        var item: [String: Any] = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let add: OSStatus = SecItemAdd(item as CFDictionary, nil)
        guard add == errSecSuccess else {
            throw WriteError(status: add)
        }
    }

    /// Delete a generic password item. May block; call off the main thread.
    ///
    /// - Parameters:
    ///   - service: The item's service attribute.
    ///   - account: The item's account attribute.
    /// - Throws: `WriteError` with the Security status; a missing item is not an error.
    @Sendable
    public static func deleteGenericPassword(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status: OSStatus = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw WriteError(status: status)
        }
    }
}
