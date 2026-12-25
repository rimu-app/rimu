import Foundation
import RimuCore

/// Deletes the secrets of removed accounts from the Keychain, and remembers
/// the addresses (never the secrets) of those that could not be deleted, or
/// whose deletion was cut short by a quit, for another try at the next launch.
@MainActor
final class LeftSecrets {
    /// The preference with the addresses whose secrets are still to be deleted.
    static let addressesKey: String = "accounts.secretsToDelete"

    /// Where the addresses are kept.
    private let preferences: PreferenceStore
    /// Where the secrets are.
    private let secrets: SecretStore
    /// The accounts being removed, by address in lower case: until the
    /// removal is over their secrets are neither deleted by a retry nor let go of.
    private var removing: Set<String> = []
    /// The deletion started last; each waits for the one before it.
    private var deletion: Task<Error?, Never>?

    /// Create the list.
    ///
    /// - Parameters:
    ///   - preferences: Where the addresses are kept.
    ///   - secrets: Where the secrets are.
    init(preferences: PreferenceStore, secrets: SecretStore) {
        self.preferences = preferences
        self.secrets = secrets
    }

    /// The addresses whose secrets are still to be deleted.
    private(set) var addresses: [String] {
        get { preferences.object(forKey: Self.addressesKey) as? [String] ?? [] }
        set { preferences.set(newValue.isEmpty ? nil : newValue, forKey: Self.addressesKey) }
    }

    /// An account is about to be removed: note its address first, so that
    /// its secret is deleted at the next launch when the app ends in between.
    ///
    /// - Parameter address: The account's address.
    func beginRemoval(_ address: String) {
        removing.insert(address.lowercased())
        list(address)
    }

    /// The account was not removed after all: its secret stays.
    ///
    /// - Parameter address: The account's address.
    func cancelRemoval(_ address: String) {
        removing.remove(address.lowercased())
        forget(address)
    }

    /// Delete the secret of an account that was removed.
    ///
    /// - Parameter address: The account's address.
    /// - Returns: What failed; it is tried again at the next launch.
    func delete(_ address: String) async -> Error? {
        removing.remove(address.lowercased())
        list(address)
        return await deleteListed(address)
    }

    /// Try the deletions that are left again (at launch). An address that an
    /// account uses is let go of: its secret is that account's.
    ///
    /// - Parameter service: Knows the accounts; nothing is deleted when they cannot be read.
    func retry(service: MailService) async {
        guard !addresses.isEmpty, let accounts = try? await Background.run({ try service.accounts() }) else {
            return
        }
        for account in accounts where !removing.contains(account.email.lowercased()) {
            forget(account.email)
        }
        for address in addresses where !removing.contains(address.lowercased()) {
            // Said in the Activity log when the account was removed.
            _ = await deleteListed(address)
        }
    }

    /// A secret is about to be stored for an address again: no deletion may
    /// come after that. Waits for one under way.
    ///
    /// - Parameter address: The address.
    /// - Returns: The addresses let go of, for `giveBack(_:service:)` when
    ///   no account uses the new secret in the end.
    func keep(_ address: String) async -> [String] {
        let left: [String] = addresses.filter { $0.lowercased() == address.lowercased() }
        forget(address)
        _ = await deletion?.value
        return left
    }

    /// Secrets that no account uses, since adding one failed: try to delete
    /// them, now and at the next launch.
    ///
    /// - Parameters:
    ///   - left: Their addresses; one an account uses after all keeps its secret.
    ///   - service: Knows the accounts.
    func giveBack(_ left: [String], service: MailService) async {
        left.forEach(list)
        await retry(service: service)
    }

    /// Delete the secret of a listed address after the deletions under way,
    /// unless it is let go of by then, and take it off the list when that worked.
    ///
    /// - Parameter address: The address.
    /// - Returns: What failed.
    private func deleteListed(_ address: String) async -> Error? {
        let next: Task<Error?, Never> = Task { [secrets, previous = deletion] in
            _ = await previous?.value
            guard addresses.contains(address) else {
                return nil
            }
            do {
                try await Background.run { try secrets.remove(for: address) }
            } catch {
                return error
            }
            // Only this spelling: the Keychain tells them apart, and another one's item may be left.
            addresses.removeAll { $0 == address }
            return nil
        }
        deletion = next
        return await next.value
    }

    /// Put an address on the list, once.
    ///
    /// - Parameter address: The address.
    private func list(_ address: String) {
        if !addresses.contains(address) {
            addresses.append(address)
        }
    }

    /// Take an address off the list, however it is capitalized.
    ///
    /// - Parameter address: The address.
    private func forget(_ address: String) {
        addresses.removeAll { $0.lowercased() == address.lowercased() }
    }
}
