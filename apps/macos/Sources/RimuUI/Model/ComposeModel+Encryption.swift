import Foundation
import RimuCore

/// Encrypting a draft (Figma "71 · Sending encrypted mail"): the lock after
/// the From address, what stands in the way of sending the message encrypted,
/// and whose keys are used. A closed lock never lets the message go
/// unencrypted: only opening it does.
extension ComposeModel {
    /// The lock to show; `nil` when the sending address has no key or
    /// certificate and the draft is not to be encrypted.
    public var encryptionLock: EncryptionLock? {
        guard draft.encrypts else {
            return encryption.check == nil ? nil : .open
        }
        return encryptionProblem == nil ? .closed : .blocked
    }

    /// Whether the signed mark shows: encrypted mail is always signed.
    public var showsSignedMark: Bool {
        signing != nil || draft.encrypts
    }

    /// What the bottom row says about encryption: first what stops the
    /// message, then a key that changed; `nil` when there is nothing to say.
    public var encryptionLine: EncryptionLine? {
        if let encryptionProblem {
            return encryptionProblem
        }
        guard draft.encrypts, let changed = encryptedRecipients.first(where: \.hasNewKey) else {
            return nil
        }
        return .newKey(text: OutgoingEncryptionText.newKey(of: recipientName(of: changed.address)))
    }

    /// The line about encryption while it is the one to show: a problem
    /// goes before the missing attachment warning, a changed key after it.
    public var bottomEncryptionLine: EncryptionLine? {
        switch encryptionLine {
        case .problem:
            return encryptionLine
        case .newKey:
            return attachmentWarning.line == nil ? encryptionLine : nil
        case nil:
            return nil
        }
    }

    /// What Zen's title bar says instead of the bottom bar it does not have:
    /// what stops the encrypted message; `nil` outside Zen.
    var zenEncryptionProblem: String? {
        isZen ? encryptionProblem?.text : nil
    }

    /// Counts the Sends held back with motion, for whatever reason: the
    /// compose window shakes and the quick reply glows when it changes.
    var heldSendEffects: Int {
        encryption.effects + attachmentWarning.effects
    }

    /// Whether the quick reply has its row about an encrypted original: not
    /// when the original is in an answer that is encrypted too.
    var showsEncryptedOriginalRow: Bool {
        leavesOutEncryptedOriginal || exposesEncryptedOriginal
    }

    /// What stops the encrypted message, as far as it is known; the core
    /// decides again when the message is queued and when it goes.
    private var encryptionProblem: EncryptionLine? {
        guard draft.encrypts else {
            return nil
        }
        // Only addresses count: text that is none has its own error.
        if !AddressList.parse(draft.bcc).addresses.isEmpty {
            return .problem(text: OutgoingEncryptionText.bcc, address: nil)
        }
        guard let check = encryption.check else {
            // No key of one's own, once the core has answered.
            return encryption.task == nil ? Self.ownProblem(.noKey, .pgp) : nil
        }
        if let problem = check.ownProblem {
            return Self.ownProblem(problem, check.kind)
        }
        for person in encryptedRecipients {
            if case .missing(let problem) = person.key {
                let name: String = recipientName(of: person.address)
                return .problem(
                    text: "\(recipientKeyProblemText(name: name, problem: problem, kind: check.kind)).",
                    address: check.kind == .pgp ? person.address : nil)
            }
        }
        return nil
    }

    /// The line about a problem with the user's own key.
    ///
    /// - Parameters:
    ///   - problem: The problem.
    ///   - kind: The kind of key.
    /// - Returns: The line.
    private static func ownProblem(_ problem: RecipientKeyProblem, _ kind: EncryptionKind) -> EncryptionLine {
        .problem(text: "\(ownKeyProblemText(problem: problem, kind: kind)).", address: nil)
    }

    /// The people of the core's last answer who are still in To or Cc.
    public var encryptedRecipients: [RecipientCheck] {
        let addressed: [String] = encryptionAddresses
        return (encryption.check?.recipients ?? []).filter { person in
            addressed.contains { SenderAddresses.same($0, person.address) }
        }
    }

    /// Whether a recipient's chip is red because the message cannot be
    /// encrypted to them.
    ///
    /// - Parameter chip: The recipient.
    /// - Returns: `true` while the lock is closed and they have no usable key.
    public func lacksKey(_ chip: RecipientChip) -> Bool {
        guard draft.encrypts, let address = AddressList.parse(chip.entry).addresses.first else {
            return false
        }
        return encryptedRecipients.contains { person in
            guard case .missing = person.key else {
                return false
            }
            return SenderAddresses.same(person.address, address)
        }
    }

    /// What a recipient is called in the line and the popover: as their chip.
    ///
    /// - Parameter address: Their address.
    /// - Returns: The name, else the address.
    public func recipientName(of address: String) -> String {
        let chips: [RecipientChip] = [AddressField.to, .cc].flatMap { self.chips(in: $0) }
        let chip: RecipientChip? = chips.first { chip in
            AddressList.parse(chip.entry).addresses.contains { SenderAddresses.same($0, address) }
        }
        return chip?.label ?? address
    }

    /// The addresses in To and Cc.
    private var encryptionAddresses: [String] {
        AddressList.parse(draft.to).addresses + AddressList.parse(draft.cc).addresses
    }

    /// Ask the core again about everyone's keys, and show the answer. Called
    /// when the draft opens, when its sender or recipients change, and by the
    /// app when keys change. The latest call wins.
    public func refreshEncryption() {
        encryption.task?.cancel()
        encryption.task = Task { [weak self] in
            await self?.askAboutKeys()
        }
    }

    /// Ask the core about everyone's keys and take its answer, unless the
    /// draft moved on or a later question was asked meanwhile.
    private func askAboutKeys() async {
        let service: MailService = mailService
        let accountID: Int64 = draft.accountID
        let from: String? = draft.fromAddress
        let addresses: [String] = encryptionAddresses
        let check: EncryptionCheck? =
            (try? await Background.run { try service.checkEncryption(accountID: accountID, from: from, to: addresses) })
            ?? nil
        guard !Task.isCancelled else {
            return
        }
        encryption.check = check
        encryption.task = nil
        releaseIfSolved()
    }

    /// After a change of the draft: another sender or other recipients have
    /// other keys, and what held a Send back may be gone.
    ///
    /// - Parameter old: The draft before the change.
    func encryptionDraftChanged(from old: ComposeDraft) {
        let changes: Bool =
            old.accountID != draft.accountID || old.fromAddress != draft.fromAddress || old.to != draft.to
            || old.cc != draft.cc
        if changes {
            refreshEncryption()
        }
        releaseIfSolved()
    }

    /// End the hold of a Send once nothing stands in the way any more.
    private func releaseIfSolved() {
        if encryptionProblem == nil {
            encryption.release()
        }
    }

    /// Click the lock (`⌥⌘E`): encrypt this message, or stop that. An
    /// answer to encrypted mail takes the original in when the lock closes,
    /// and gives it up when the lock opens, in one step with it: at no moment
    /// is a draft with the original in it unencrypted by this. When it
    /// cannot be told what came with the original, the first click takes
    /// the original out and asks to check the rest, the next opens the lock.
    public func toggleEncryption() async {
        guard acceptsEdits, phase == .editing, encryptionLock != nil else {
            return
        }
        if draft.encrypts {
            if sendsEncryptedOriginal {
                await removeEncryptedOriginal(openingLock: true)
            } else {
                draft.encrypts = false
            }
            return
        }
        draft.encrypts = true
        refreshEncryption()
        if leavesOutEncryptedOriginal {
            await includeEncryptedOriginal()
        }
    }

    /// Whether a Send may go on: asks the core about the keys as they are
    /// now, and holds the Send back when the message cannot be encrypted.
    /// Pressing Send again asks again; it never sends unencrypted.
    ///
    /// - Returns: `true` for a message that is not to be encrypted or can be.
    func encryptionAllowsSend() async -> Bool {
        guard draft.encrypts else {
            return true
        }
        encryption.isChecking = true
        defer { encryption.isChecking = false }
        refreshEncryption()
        await encryption.task?.value
        guard let problem = encryptionProblem else {
            return true
        }
        encryption.hold(problem.text)
        return false
    }

    /// "Add key…": keep a person's public key from a file and ask again.
    ///
    /// - Parameters:
    ///   - address: The person.
    ///   - panels: The file panels.
    public func addRecipientKey(for address: String, panels: KeyPanels) async {
        guard let url = await panels.chooseFile() else {
            return
        }
        guard let bytes = try? await Background.run({ try Data(contentsOf: url) }) else {
            sendError = "Could not read the file"
            return
        }
        let service: MailService = mailService
        do {
            switch try await Background.run({ try service.addSenderPgpKey(bytes: bytes, address: address) }) {
            case .notAKey:
                sendError = "Not a PGP public key"
            case .otherAddress:
                sendError = "Not a key for \(address)"
            case .added:
                sendError = nil
                refreshEncryption()
            }
        } catch {
            sendError = "Could not keep the key: \(ErrorText.describe(error))"
        }
    }
}

extension RecipientCheck {
    /// Whether the person's key is another one than before.
    var hasNewKey: Bool {
        switch key {
        case .pgp(_, _, _, let isNew): return isNew
        case .smime, .missing: return false
        }
    }
}
