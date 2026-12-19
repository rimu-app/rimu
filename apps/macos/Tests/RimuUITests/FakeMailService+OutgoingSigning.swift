import Foundation
import RimuCore
import RimuUI

/// Signing outgoing mail in the in-memory `MailService`: each account's
/// choice, and the addresses that have something to sign with.
final class FakeOutgoingSigningStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// Each account's choice.
    private var choices: [Int64: OutgoingSigning] = [:]
    /// The lower-cased addresses that have a certificate or key, by kind.
    private var able: [OutgoingSigning: Set<String>] = [:]
    /// The error the store throws, if set.
    private var failure: RimuError?

    /// Give an address something to sign with.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - signing: The kind of certificate or key.
    func allow(_ email: String, _ signing: OutgoingSigning) {
        lock.withLock { able[signing, default: []].insert(email.lowercased()) }
    }

    /// Make the store fail, or stop failing.
    ///
    /// - Parameter error: The error to throw; `nil` to succeed again.
    func fail(with error: RimuError?) {
        lock.withLock { failure = error }
    }

    /// An account's choice.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The choice; `nil` for off.
    /// - Throws: The error set with `fail(with:)`.
    func choice(of accountID: Int64) throws -> OutgoingSigning? {
        try lock.withLock {
            if let failure { throw failure }
            return choices[accountID]
        }
    }

    /// Store an account's choice.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - signing: The choice; `nil` for off.
    /// - Throws: The error set with `fail(with:)`.
    func setChoice(of accountID: Int64, _ signing: OutgoingSigning?) throws {
        try lock.withLock {
            if let failure { throw failure }
            choices[accountID] = signing
        }
    }

    /// Whether an address has something of a kind to sign with.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - signing: The kind.
    /// - Returns: Whether it was allowed.
    func can(_ email: String, _ signing: OutgoingSigning) -> Bool {
        lock.withLock { able[signing]?.contains(email.lowercased()) ?? false }
    }
}

extension FakeMailService {
    /// The account's stored choice.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The choice; `nil` for off.
    /// - Throws: The store's set error.
    func signOutgoing(accountID: Int64) throws -> OutgoingSigning? {
        try outgoingSigningStore.choice(of: accountID)
    }

    /// Store the account's choice.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - signing: The choice; `nil` for off.
    /// - Throws: The store's set error.
    func setSignOutgoing(accountID: Int64, signing: OutgoingSigning?) throws {
        try outgoingSigningStore.setChoice(of: accountID, signing)
    }

    /// The account's choice when the sending address (the account's own
    /// when none is chosen) was allowed that kind.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - from: The chosen sending address.
    /// - Returns: How the message will be signed; `nil` for unsigned.
    /// - Throws: The store's set error.
    func signsFrom(accountID: Int64, from: String?) throws -> OutgoingSigning? {
        guard let choice = try outgoingSigningStore.choice(of: accountID) else {
            return nil
        }
        let address: String? = try from ?? accounts().first { $0.id == accountID }?.email
        guard let address, outgoingSigningStore.can(address, choice) else {
            return nil
        }
        return choice
    }
}
