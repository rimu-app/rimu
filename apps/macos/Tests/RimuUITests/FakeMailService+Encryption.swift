import Foundation
import RimuCore
import RimuUI

/// The user's keys in the in-memory `MailService`: a "key file" is the
/// text `key:<id>` (unlocked) or `locked:<passphrase>:<id>`; anything else
/// is not a key. Calls are kept here and not in the fake's call log.
final class FakeEncryptionStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The secret keys the core holds, by account id.
    private var secrets: [Int64: Data] = [:]
    /// The certificates "in the Keychain", by address.
    private var certificates: [String: OwnSmimeCertificate] = [:]
    /// The search choice.
    private var searches: Bool = false
    /// The messages that are encrypted and open.
    private var opened: Set<UInt64> = []
    /// How many times lists were brought in line.
    private var relists: Int = 0
    /// How many times the Keychain's certificates were read.
    private var keychainReads: Int = 0
    /// How many messages a relist reports as changed.
    private var relistChanges: UInt64 = 0
    /// The senders' keys that were added, by address.
    private var senderKeys: [String: Data] = [:]
    /// The error `setSearchEncryptedMail` throws, if set.
    private var failure: RimuError?
    /// Called when an encrypted original is asked for, outside the lock.
    private var originalAction: (@Sendable () throws -> Void)?
    /// Every search choice that was handed over, in the order it took effect or failed.
    private var choices: [Bool] = []
    /// Whether the search is being turned off: it is off, and not stored yet.
    private var isTurningOff: Bool = false
    /// Called before a search choice is stored, outside the lock; throws to fail it.
    private var choiceHook: (@Sendable (Bool) throws -> Void)?
    /// Called once the search choice was read, outside the lock.
    private var choiceReadHook: (@Sendable () -> Void)?
    /// Called before a key file is read, outside the lock (a key that takes long).
    private var importHook: (@Sendable () -> Void)?

    /// Have something called before every key file that is read.
    ///
    /// - Parameter hook: What is called.
    func beforeImport(_ hook: @escaping @Sendable () -> Void) {
        lock.withLock { importHook = hook }
    }

    /// Have something called before every search choice that is stored.
    ///
    /// - Parameter hook: What is called with the choice; what it throws fails that choice.
    func beforeSearchChoice(_ hook: @escaping @Sendable (Bool) throws -> Void) {
        lock.withLock { choiceHook = hook }
    }

    /// Have something called after every reading of the search choice, before it is returned.
    ///
    /// - Parameter hook: What is called; `nil` for nothing.
    func afterReadingSearchChoice(_ hook: (@Sendable () -> Void)?) {
        lock.withLock { choiceReadHook = hook }
    }

    /// Every search choice that was stored or failed, in that order.
    var searchChoices: [Bool] { lock.withLock { choices } }

    /// The secret key the core holds for an account.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The key, or `nil`.
    func secret(forAccount accountID: Int64) -> Data? {
        lock.withLock { secrets[accountID] }
    }

    /// How many times lists were brought in line.
    var relistCount: Int { lock.withLock { relists } }
    /// Say how many messages the next changes of the choice or the keys list differently.
    ///
    /// - Parameter count: How many.
    func setRelistChanges(_ count: UInt64) {
        lock.withLock { relistChanges = count }
    }

    /// How many times the Keychain's certificates were read.
    var keychainReadCount: Int { lock.withLock { keychainReads } }

    /// Put a certificate "in the Keychain".
    ///
    /// - Parameters:
    ///   - certificate: The certificate.
    ///   - email: Its address.
    func addCertificate(_ certificate: OwnSmimeCertificate, for email: String) {
        lock.withLock { certificates[email] = certificate }
    }

    /// Make a message encrypted mail that opens with the user's keys.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - opens: Whether it opens; `false` once the key is gone.
    func setOpens(_ messageID: UInt64, _ opens: Bool = true) {
        lock.withLock {
            if opens { opened.insert(messageID) } else { opened.remove(messageID) }
        }
    }

    /// Whether a message is encrypted mail that opens.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: What `setOpens` said.
    func opens(_ messageID: UInt64) -> Bool {
        lock.withLock { opened.contains(messageID) }
    }

    /// What to do when an encrypted original is asked for, before it is
    /// given: a test can wait here, or throw.
    ///
    /// - Parameter action: The action; `nil` for none.
    func onOriginal(_ action: (@Sendable () throws -> Void)?) {
        lock.withLock { originalAction = action }
    }

    /// Run the action set with `onOriginal`, on the caller's thread.
    func originalAsked() throws {
        try lock.withLock { originalAction }?()
    }

    /// Make storing the search choice fail, or stop failing.
    ///
    /// - Parameter error: The error to throw; `nil` to succeed again.
    func fail(with error: RimuError?) {
        lock.withLock { failure = error }
    }

    /// What a key's bytes describe.
    ///
    /// - Parameters:
    ///   - secret: The key as the fake hands it out (`key:<id>:<email>`).
    /// - Returns: The key's description, or `nil` for other bytes.
    static func info(_ secret: Data) -> PgpKeyInfo? {
        let parts: [Substring] = String(decoding: secret, as: UTF8.self).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "key" else {
            return nil
        }
        return PgpKeyInfo(
            keyId: String(parts[1]), fingerprint: String(parts[1]) + String(parts[1]), emails: [String(parts[2])],
            publicArmored: "PUBLIC \(parts[1])")
    }

    /// See `EncryptionService.generatePgpKey(name:email:)`.
    ///
    /// - Parameters:
    ///   - name: The owner's name.
    ///   - email: The address.
    /// - Returns: A key with the id `0123456789ABCDEF`.
    func generate(name: String, email: String) -> NewPgpKey? {
        let secret: Data = Data("key:0123456789ABCDEF:\(email)".utf8)
        return Self.info(secret).map { NewPgpKey(secret: secret, info: $0) }
    }

    /// See `EncryptionService.importPgpKey(bytes:passphrase:)`.
    ///
    /// - Parameters:
    ///   - bytes: `key:<id>` or `locked:<passphrase>:<id>`.
    ///   - passphrase: The passphrase.
    /// - Returns: The outcome.
    func importKey(bytes: Data, passphrase: String?) -> PgpImport {
        lock.withLock { importHook }?()
        let parts: [Substring] = String(decoding: bytes, as: UTF8.self).split(separator: ":", omittingEmptySubsequences: false)
        let id: String
        if parts.count == 2, parts[0] == "key" {
            id = String(parts[1])
        } else if parts.count == 3, parts[0] == "locked" {
            guard let passphrase else {
                return .needsPassphrase
            }
            guard passphrase == parts[1] else {
                return .wrongPassphrase
            }
            id = String(parts[2])
        } else {
            return .notAKey
        }
        let secret: Data = Data("key:\(id):imported@example.com".utf8)
        guard let info = Self.info(secret) else {
            return .notAKey
        }
        return .imported(key: NewPgpKey(secret: secret, info: info))
    }

    /// See `EncryptionService.addSenderPgpKey(bytes:address:)`.
    ///
    /// - Parameters:
    ///   - bytes: `public:<address>`; anything else is not a key.
    ///   - address: The sender.
    /// - Returns: The outcome.
    func addSenderKey(bytes: Data, address: String) -> SenderKeyImport {
        let parts: [Substring] = String(decoding: bytes, as: UTF8.self).split(separator: ":")
        guard parts.count == 2, parts[0] == "public" else {
            return .notAKey
        }
        guard parts[1] == address else {
            return .otherAddress
        }
        lock.withLock { senderKeys[address] = bytes }
        return .added
    }

    /// The senders a key was added for.
    var senderKeyAddresses: [String] { lock.withLock { senderKeys.keys.sorted() } }

    /// The accounts a key is held for.
    ///
    /// - Returns: Their ids, in no particular order.
    func secretOwners() -> [Int64] {
        lock.withLock { Array(secrets.keys) }
    }

    /// See `EncryptionService.setPgpSecretKey(accountID:secret:)`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - secret: The key, or `nil`.
    /// - Returns: Whether anything changed.
    func setSecret(accountID: Int64, secret: Data?) -> Bool {
        lock.withLock {
            let changed: Bool = secrets[accountID] != secret
            secrets[accountID] = secret
            return changed
        }
    }

    /// See `EncryptionService.smimeCertificate(email:)`.
    ///
    /// - Parameter email: The address.
    /// - Returns: The certificate, or `nil`.
    func certificate(for email: String) -> OwnSmimeCertificate? {
        lock.withLock { certificates[email] }
    }

    /// See `EncryptionService.loadKeychainIdentities()`.
    ///
    /// - Returns: How many certificates there are.
    func readKeychain() -> UInt32 {
        lock.withLock {
            keychainReads += 1
            return UInt32(certificates.count)
        }
    }

    /// See `EncryptionService.searchEncryptedMail()`.
    ///
    /// - Returns: The choice.
    func searchChoice() -> Bool {
        let choice: Bool = lock.withLock { searches && !isTurningOff }
        lock.withLock { choiceReadHook }?()
        return choice
    }

    /// The choice as it is stored.
    var storedSearchChoice: Bool {
        lock.withLock { searches }
    }

    /// See `EncryptionService.setSearchEncryptedMail(on:)`.
    ///
    /// - Parameter on: The choice.
    /// - Returns: `relistChanges`.
    func setSearchChoice(_ on: Bool) throws -> UInt64 {
        let hook: (@Sendable (Bool) throws -> Void)? = lock.withLock { choiceHook }
        // As the core does: off at once, stored a moment later.
        lock.withLock { isTurningOff = !on }
        let refusal: Result<Void, Error> = Result { try hook?(on) }
        return try lock.withLock {
            isTurningOff = false
            choices.append(on)
            try refusal.get()
            if let failure { throw failure }
            searches = on
            return relistChanges
        }
    }

    /// See `EncryptionService.relistEncryptedMail()`.
    ///
    /// - Returns: `relistChanges`.
    func relist() -> UInt64 {
        lock.withLock {
            relists += 1
            return relistChanges
        }
    }
}

extension FakeMailService {
    /// See `EncryptionService.addSenderPgpKey(bytes:address:)`.
    ///
    /// - Parameters:
    ///   - bytes: The key file.
    ///   - address: The sender.
    /// - Returns: The outcome.
    func addSenderPgpKey(bytes: Data, address: String) throws -> SenderKeyImport {
        encryptionStore.addSenderKey(bytes: bytes, address: address)
    }

    /// See `EncryptionService.generatePgpKey(name:email:)`.
    ///
    /// - Parameters:
    ///   - name: The owner's name.
    ///   - email: The address.
    /// - Returns: The key.
    func generatePgpKey(name: String, email: String) -> NewPgpKey? {
        encryptionStore.generate(name: name, email: email)
    }

    /// See `EncryptionService.importPgpKey(bytes:passphrase:)`.
    ///
    /// - Parameters:
    ///   - bytes: The key file.
    ///   - passphrase: The passphrase.
    /// - Returns: The outcome.
    func importPgpKey(bytes: Data, passphrase: String?) -> PgpImport {
        encryptionStore.importKey(bytes: bytes, passphrase: passphrase)
    }

    /// See `EncryptionService.setPgpSecretKey(accountID:secret:)`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - secret: The key, or `nil`.
    /// - Returns: Whether anything changed.
    func setPgpSecretKey(accountID: Int64, secret: Data?) -> Bool {
        encryptionStore.setSecret(accountID: accountID, secret: secret)
    }

    /// See `EncryptionService.pgpKeyInfo(accountID:)`.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The key's description, or `nil`.
    func pgpKeyInfo(accountID: Int64) -> PgpKeyInfo? {
        encryptionStore.secret(forAccount: accountID).flatMap(FakeEncryptionStore.info)
    }

    /// The secret key the fake core holds for the account with an address.
    ///
    /// - Parameter email: The account's address, exactly as it was added.
    /// - Returns: The key, or `nil` without one or without such an account.
    func pgpSecret(for email: String) -> Data? {
        guard let account = ((try? accounts()) ?? []).first(where: { $0.email == email }) else {
            return nil
        }
        return encryptionStore.secret(forAccount: account.id)
    }

    /// See `EncryptionService.loadKeychainIdentities()`.
    ///
    /// - Returns: How many certificates there are.
    func loadKeychainIdentities() -> UInt32 {
        encryptionStore.readKeychain()
    }

    /// See `EncryptionService.smimeCertificate(email:)`.
    ///
    /// - Parameter email: The address.
    /// - Returns: The certificate, or `nil`.
    func smimeCertificate(email: String) -> OwnSmimeCertificate? {
        encryptionStore.certificate(for: email)
    }

    /// See `EncryptionService.searchEncryptedMail()`.
    ///
    /// - Returns: The choice.
    func searchEncryptedMail() -> Bool {
        encryptionStore.searchChoice()
    }

    /// See `EncryptionService.storedSearchEncryptedMail()`.
    ///
    /// - Returns: The stored choice.
    func storedSearchEncryptedMail() throws -> Bool {
        encryptionStore.storedSearchChoice
    }

    /// See `EncryptionService.setSearchEncryptedMail(on:)`.
    ///
    /// - Parameter on: The choice.
    /// - Returns: How many messages the test says are listed differently.
    func setSearchEncryptedMail(on: Bool) throws -> UInt64 {
        try encryptionStore.setSearchChoice(on)
    }

    /// See `EncryptionService.relistEncryptedMail()`.
    ///
    /// - Returns: Zero.
    func relistEncryptedMail() throws -> UInt64 {
        encryptionStore.relist()
    }

    /// An answer as the core gives it: for encrypted mail that opens,
    /// without the original, its files and its subject.
    ///
    /// - Parameters:
    ///   - whole: The answer with the original.
    ///   - messageID: The message answered.
    /// - Returns: The answer to hand out.
    func withholding(_ whole: DraftInfo, messageID: UInt64) -> DraftInfo {
        guard encryptionStore.opens(messageID) else {
            return whole
        }
        var draft: DraftInfo = whole
        draft.subject = whole.forwardOf == nil ? "Re: Encrypted message" : "Fwd: Encrypted message"
        draft.markdown = "\n\n"
        draft.quoted = nil
        draft.attachments = []
        draft.answersEncrypted = true
        return draft
    }

    /// See `EncryptionService.encryptedOriginal(messageId:kind:)`.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - kind: How it is answered.
    /// - Returns: The whole answer's parts, for a message `setOpens` named.
    func encryptedOriginal(messageId: UInt64, kind: AnswerKind) throws -> EncryptedOriginal? {
        try encryptionStore.originalAsked()
        guard encryptionStore.opens(messageId) else {
            return nil
        }
        let whole: DraftInfo
        let withheld: String
        switch kind {
        case .reply:
            whole = try wholeReplyDraft(messageId: messageId, replyAll: false)
            withheld = "Re: Encrypted message"
        case .forward:
            whole = try wholeForwardDraft(messageId: messageId)
            withheld = "Fwd: Encrypted message"
        }
        return EncryptedOriginal(
            subject: whole.subject, withheldSubject: withheld,
            quoted: whole.quoted ?? Self.replyOriginal(of: messageId), attachments: whole.attachments)
    }
}
