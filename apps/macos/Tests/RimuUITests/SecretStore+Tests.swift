import Foundation

@testable import RimuUI

/// Secret stores for tests. The app's own stores name every Keychain
/// operation; a test names the ones it looks at, and the rest do nothing.
extension SecretStore {
    /// A store that finds secrets and forgets what is written or deleted.
    ///
    /// - Parameters:
    ///   - dataDirectory: The data directory.
    ///   - keychain: The lookup.
    init(dataDirectory: URL, keychain: @escaping KeychainLookup) {
        self.init(dataDirectory: dataDirectory, writer: { _, _, _ in }, remover: { _, _ in }, keychain: keychain)
    }

    /// A store that finds and writes secrets and deletes none.
    ///
    /// - Parameters:
    ///   - dataDirectory: The data directory.
    ///   - writer: The writer.
    ///   - keychain: The lookup.
    init(dataDirectory: URL, writer: @escaping KeychainWriter, keychain: @escaping KeychainLookup) {
        self.init(dataDirectory: dataDirectory, writer: writer, remover: { _, _ in }, keychain: keychain)
    }
}
