import AppKit

/// Apple's Keychain Access, where the user adds a certificate with its key.
@MainActor
enum KeychainAccessApp {
    /// Its bundle identifier.
    private static let identifier: String = "com.apple.keychainaccess"

    /// Open it, wherever this macOS keeps it.
    static func open() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
