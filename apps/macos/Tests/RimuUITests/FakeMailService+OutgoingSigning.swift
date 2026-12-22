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
    private var able: [OutgoingSigning: [String]] = [:]
    /// The error the store throws, if set.
    private var failure: RimuError?
    /// What the app said about reading the PGP keys, each time it said so.
    private var keysReadReports: [Bool] = []
    /// The accounts named in each handover of the PGP keys.
    private var accountsReadReports: [[Int64]] = []
    /// How often the app said this run has no Keychain certificates.
    private var noKeychainReports: Int = 0
    /// The saved drafts queued again by Undo of Cancel.
    private var cancelledSentAgain: [Int64] = []

    /// What the app reported about reading the PGP keys, oldest first.
    var pgpKeysReadReports: [Bool] {
        lock.withLock { keysReadReports }
    }

    /// How often the app said this run has no Keychain certificates.
    var noKeychainIdentitiesCount: Int {
        lock.withLock { noKeychainReports }
    }

    /// The saved drafts Undo of Cancel queued again, oldest first.
    var cancelledDraftsSentAgain: [Int64] {
        lock.withLock { cancelledSentAgain }
    }

    /// Note a report about reading the PGP keys.
    ///
    /// - Parameter complete: Whether every key store was read.
    func notePgpKeysRead(_ complete: Bool) {
        lock.withLock { keysReadReports.append(complete) }
    }

    /// Note which accounts' key stores the app said it read.
    ///
    /// - Parameter accounts: Their ids.
    func noteAccountsRead(_ accounts: [Int64]) {
        lock.withLock { accountsReadReports.append(accounts) }
    }

    /// The accounts named in each handover of the PGP keys, oldest first.
    var pgpAccountsReadReports: [[Int64]] {
        lock.withLock { accountsReadReports }
    }

    /// Note that the app said this run has no Keychain certificates.
    func noteNoKeychainIdentities() {
        lock.withLock { noKeychainReports += 1 }
    }

    /// Note an Undo of Cancel.
    ///
    /// - Parameter draftID: The saved draft queued again.
    func noteCancelledSentAgain(_ draftID: Int64) {
        lock.withLock { cancelledSentAgain.append(draftID) }
    }

    /// Give an address something to sign with.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - signing: The kind of certificate or key.
    func allow(_ email: String, _ signing: OutgoingSigning) {
        lock.withLock { able[signing, default: []].append(email) }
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
        lock.withLock { able[signing]?.contains { SenderAddresses.same($0, email) } ?? false }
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

    /// Hold a draft being sent to the sender its editor showed, as the
    /// core does.
    ///
    /// - Parameter draft: The draft.
    /// - Returns: The draft without that sender, to be recorded.
    /// - Throws: `RimuError.SenderChanged` when it would go out from
    ///   another address or without the signature shown.
    func checkingSender(_ draft: DraftInfo) throws -> DraftInfo {
        var checked: DraftInfo = draft
        checked.expectedSender = nil
        guard let shown = draft.expectedSender, let account = try accounts().first(where: { $0.id == draft.accountId }) else {
            return checked
        }
        let address: String = SenderAddresses.address(draft.fromAddress, of: account).email
        let changed: RimuError = .SenderChanged(message: "the sender changed since Send was pressed")
        guard address.utf8.elementsEqual(shown.email.utf8) else {
            throw changed
        }
        let signing: OutgoingSigning? = shown.signing == nil ? nil : try signsFrom(accountID: draft.accountId, from: draft.fromAddress)
        guard signing == shown.signing else {
            throw changed
        }
        return checked
    }

    /// The account's choice when the sending address was allowed that
    /// kind. The address is resolved as the store does: the chosen one if
    /// the account has it, else the account's default.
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
        guard let account = try accounts().first(where: { $0.id == accountID }) else {
            return nil
        }
        let address: String = SenderAddresses.address(from, of: account).email
        return outgoingSigningStore.can(address, choice) ? choice : nil
    }

    /// See `OutgoingSigningService.setPgpSecretKeys(keys:accountsRead:)`.
    /// As the core, it replaces every key it held, takes only bytes it
    /// can read as a key (the fake's `key:<id>:<email>` form), and reports
    /// the lookup complete only when every key was taken and every account
    /// it has was read.
    ///
    /// - Parameters:
    ///   - keys: Each account's stored key.
    ///   - accountsRead: The accounts whose key store was read.
    /// - Returns: Whether the lookup is complete.
    func setPgpSecretKeys(keys: [StoredPgpSecret], accountsRead: [Int64]) -> Bool {
        let existing: [Int64] = ((try? accounts()) ?? []).map(\.id)
        var complete: Bool = existing.allSatisfy { accountsRead.contains($0) }
        // The batch replaces what was held: an account it does not name has no key.
        let named: Set<Int64> = Set(keys.map(\.accountId))
        for owner in encryptionStore.secretOwners() where !named.contains(owner) {
            _ = encryptionStore.setSecret(accountID: owner, secret: nil)
        }
        for key in keys {
            if FakeEncryptionStore.info(key.secret) != nil {
                _ = encryptionStore.setSecret(accountID: key.accountId, secret: key.secret)
            } else {
                _ = encryptionStore.setSecret(accountID: key.accountId, secret: nil)
                complete = false
            }
        }
        outgoingSigningStore.notePgpKeysRead(complete)
        outgoingSigningStore.noteAccountsRead(accountsRead)
        return complete
    }

    /// See `OutgoingSigningService.useNoKeychainIdentities()`.
    func useNoKeychainIdentities() {
        outgoingSigningStore.noteNoKeychainIdentities()
    }

    /// See `OutgoingSigningService.sendCancelledAgain(savedDraftId:undoSeconds:)`;
    /// queues the saved draft as it is at this moment, as `send` does,
    /// and notes that it came from Undo of Cancel.
    ///
    /// - Parameters:
    ///   - savedDraftId: The saved draft.
    ///   - undoSeconds: The undo-send delay.
    /// - Returns: A new outbox id.
    /// - Throws: The fake's send error, or `RimuError.NotFound` for a draft that is gone.
    func sendCancelledAgain(savedDraftId: Int64, undoSeconds: UInt32) throws -> Int64 {
        let draft: DraftInfo = try loadDraft(draftId: savedDraftId)
        let id: Int64 = try send(draft: draft, savedDraftId: savedDraftId, undoSeconds: undoSeconds)
        outgoingSigningStore.noteCancelledSentAgain(savedDraftId)
        return id
    }
}
