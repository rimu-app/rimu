import Foundation
import RimuCore
import RimuUI

/// Encrypting outgoing mail in the in-memory `MailService`: which sending
/// addresses can, and what is known of the recipients' keys.
final class FakeOutgoingEncryptionStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// How each sending address encrypts, by lower-cased address.
    private var senders: [String: EncryptionKind] = [:]
    /// What is wrong with a sender's own key, by lower-cased address.
    private var ownProblems: [String: RecipientKeyProblem] = [:]
    /// The recipients' keys, by lower-cased address.
    private var keys: [String: RecipientKeyState] = [:]
    /// The passphrases private keys were exported with, by account.
    private var exports: [Int64: String] = [:]

    /// Let an address encrypt.
    ///
    /// - Parameters:
    ///   - email: The sending address.
    ///   - kind: How; `nil` for no key.
    ///   - problem: What is wrong with its key.
    func setSender(_ email: String, _ kind: EncryptionKind?, problem: RecipientKeyProblem? = nil) {
        lock.withLock {
            senders[email.lowercased()] = kind
            ownProblems[email.lowercased()] = problem
        }
    }

    /// Set what is known of a recipient's key.
    ///
    /// - Parameters:
    ///   - email: The recipient.
    ///   - key: The key; `nil` for none.
    func setKey(_ email: String, _ key: RecipientKeyState?) {
        lock.withLock { keys[email.lowercased()] = key }
    }

    /// The passphrase an account's private key was exported with.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The passphrase, or `nil`.
    func exportPassphrase(of accountID: Int64) -> String? {
        lock.withLock { exports[accountID] }
    }

    /// Note an export of a private key.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - passphrase: The passphrase.
    func noteExport(of accountID: Int64, passphrase: String) {
        lock.withLock { exports[accountID] = passphrase }
    }

    /// Answer as the core does.
    ///
    /// - Parameters:
    ///   - from: The sending address.
    ///   - to: The recipients.
    /// - Returns: The answer; `nil` when the sender has no key.
    func check(from: String, to: [String]) -> EncryptionCheck? {
        lock.withLock {
            guard let kind = senders[from.lowercased()] else {
                return nil
            }
            let people: [RecipientCheck] = to.map {
                RecipientCheck(address: $0, key: keys[$0.lowercased()] ?? .missing(problem: .noKey))
            }
            return EncryptionCheck(kind: kind, ownProblem: ownProblems[from.lowercased()], recipients: people)
        }
    }
}

extension FakeMailService {
    /// See `OutgoingEncryptionService.checkEncryption(accountID:from:to:)`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - from: The chosen sending address; `nil` for the account's default.
    ///   - to: The recipients.
    /// - Returns: What the store says; `nil` for a sender without a key.
    /// - Throws: Nothing in the fake beyond what `accounts()` throws.
    func checkEncryption(accountID: Int64, from: String?, to: [String]) throws -> EncryptionCheck? {
        guard let account = try accounts().first(where: { $0.id == accountID }) else {
            return nil
        }
        return outgoingEncryptionStore.check(from: SenderAddresses.address(from, of: account).email, to: to)
    }

    /// See `OutgoingEncryptionService.exportPgpSecretKey(accountID:passphrase:)`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - passphrase: The passphrase.
    /// - Returns: A made-up armored key; `nil` for an account without one.
    func exportPgpSecretKey(accountID: Int64, passphrase: String) -> String? {
        guard encryptionStore.secret(forAccount: accountID) != nil, !passphrase.isEmpty else {
            return nil
        }
        outgoingEncryptionStore.noteExport(of: accountID, passphrase: passphrase)
        return "-----BEGIN PGP PRIVATE KEY BLOCK-----"
    }
}
