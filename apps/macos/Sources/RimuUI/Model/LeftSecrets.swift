import Foundation
import RimuCore

/// Deletes the secrets of removed accounts from the Keychain, and remembers
/// the addresses (never the secrets) of those that could not be deleted, or
/// whose deletion was cut short by a quit, for another try at the next launch.
/// The Keychain tells "One@example.com" from "one@example.com", so each
/// spelling is an item of its own here: only the one an account has is its sign-in.
/// The removal of an account and a sign-in for the same address take turns:
/// each has the address to itself from its first step to its last.
@MainActor
final class LeftSecrets {
    /// The preference with the addresses whose secrets are still to be deleted.
    static let addressesKey: String = "accounts.secretsToDelete"

    /// Where the addresses are kept.
    private let preferences: PreferenceStore
    /// Where the secrets are.
    private let secrets: SecretStore
    /// The addresses, in lower case, a removal or a sign-in has now, each
    /// with those that wait for it, first come first served. A retry
    /// neither deletes the secret of such an address nor lets go of it.
    private var turns: [String: [CheckedContinuation<Void, Never>]] = [:]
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
    /// Waits for a sign-in with the address that is being stored. Ends with
    /// `cancelRemoval(_:)` or `delete(_:)`.
    ///
    /// - Parameter address: The account's address.
    func beginRemoval(_ address: String) async {
        await takeTurn(address)
        list(address)
    }

    /// The account was not removed after all: its secret stays.
    ///
    /// - Parameter address: The account's address.
    func cancelRemoval(_ address: String) {
        forget(address)
        endTurn(address)
    }

    /// Delete the secret of an account that was removed, and what is left of
    /// other spellings of its address; a sign-in with the address may be
    /// stored after that.
    ///
    /// - Parameter address: The account's address.
    /// - Returns: What failed for the account's own; all of it is tried again at the next launch.
    func delete(_ address: String) async -> Error? {
        defer { endTurn(address) }
        let failure: Error? = await deleteListed(address)
        for other in addresses where other != address && other.lowercased() == address.lowercased() {
            _ = await deleteListed(other)
        }
        return failure
    }

    /// Try the deletions that are left again (at launch). An address that an
    /// account uses is let go of: its secret is that account's.
    ///
    /// - Parameter service: Knows the accounts; nothing is deleted when they cannot be read.
    func retry(service: MailService) async {
        guard !addresses.isEmpty, let accounts = try? await Background.run({ try service.accounts() }) else {
            return
        }
        for account in accounts where turns[account.email.lowercased()] == nil {
            forget(account.email)
        }
        for address in addresses where turns[address.lowercased()] == nil {
            // Said in the Activity log when the account was removed.
            _ = await deleteListed(address)
        }
    }

    /// A secret is about to be stored for an address again: no deletion may
    /// come after that. Waits for one under way, and for the whole removal
    /// of an account with the address. Another spelling stays on the list:
    /// its item is not the one that is replaced. Ends with `settled(_:)`.
    ///
    /// - Parameter address: The address.
    /// - Returns: The addresses let go of, for `giveBack(_:service:)` when
    ///   no account uses the new secret in the end.
    func keep(_ address: String) async -> [String] {
        await takeTurn(address)
        let left: [String] = addresses.filter { $0 == address }
        forget(address)
        _ = await deletion?.value
        return left
    }

    /// The account a secret was stored for is added, or could not be and the
    /// Keychain is as it was before: the address is free again.
    ///
    /// - Parameter address: The address given to `keep(_:)`.
    func settled(_ address: String) {
        endTurn(address)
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
            forget(address)
            return nil
        }
        deletion = next
        return await next.value
    }

    /// Have an address to oneself, after whoever has it now.
    ///
    /// - Parameter address: The address.
    private func takeTurn(_ address: String) async {
        let key: String = address.lowercased()
        guard turns[key] != nil else {
            turns[key] = []
            return
        }
        await withCheckedContinuation { turns[key]?.append($0) }
    }

    /// Give an address to the one that waits longest for it, if any does.
    ///
    /// - Parameter address: The address.
    private func endTurn(_ address: String) {
        let key: String = address.lowercased()
        guard let waiting = turns[key], !waiting.isEmpty else {
            turns[key] = nil
            return
        }
        turns[key]?.removeFirst()
        waiting[0].resume()
    }

    /// Put an address on the list, once.
    ///
    /// - Parameter address: The address.
    private func list(_ address: String) {
        if !addresses.contains(address) {
            addresses.append(address)
        }
    }

    /// Take an address off the list, in this spelling only: another one's item may be left.
    ///
    /// - Parameter address: The address.
    private func forget(_ address: String) {
        addresses.removeAll { $0 == address }
    }
}
