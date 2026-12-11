import Foundation
import RimuCore

/// Keeping the Keychain's refresh token current. Microsoft hands out a new
/// refresh token whenever an access token is fetched, and the older one
/// stops working after a while; the core holds the newer one in memory and
/// tells it when asked (`MailService.rotatedSecret`). A password is never
/// replaced, and Google keeps its refresh token, so only accounts that sign
/// in with Microsoft are asked about.
enum SecretRotation {
    /// Whether a sign-in method's secret can be replaced by the provider.
    ///
    /// - Parameter auth: The sign-in method.
    /// - Returns: `true` for Microsoft.
    static func rotates(_ auth: AuthMethod) -> Bool {
        switch auth {
        case .microsoft:
            return true
        case .password, .google:
            return false
        }
    }

    /// The secret to keep after the core used one: its replacement when the
    /// provider replaced it, else the secret itself. Blocks briefly; call
    /// off the main thread.
    ///
    /// - Parameters:
    ///   - secret: The secret that was passed to the core.
    ///   - auth: The account's sign-in method.
    ///   - service: The mail core.
    /// - Returns: The secret to store.
    static func newest(of secret: String, auth: AuthMethod, service: MailService) -> String {
        guard rotates(auth), let newer = service.rotatedSecret(secret: secret), !newer.isEmpty else {
            return secret
        }
        return newer
    }

    /// Store the replacement of a secret the core just used, if there is
    /// one. A Keychain failure is left for the next round: the older token
    /// keeps working meanwhile. Blocks; call off the main thread.
    ///
    /// - Parameters:
    ///   - secret: The secret that was passed to the core.
    ///   - auth: The account's sign-in method.
    ///   - email: The account's address, the Keychain key.
    ///   - service: The mail core.
    ///   - secrets: The secret store.
    static func keep(_ secret: String, auth: AuthMethod, for email: String, service: MailService, secrets: SecretStore) {
        let newer: String = newest(of: secret, auth: auth, service: service)
        guard newer != secret else {
            return
        }
        try? secrets.store(newer, for: email)
    }
}
