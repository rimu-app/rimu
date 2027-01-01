import Foundation
import RimuCore

/// The words about the original of an encrypted message in an answer to it
/// (Figma "Reply to encrypted mail", 650:86234 light, 650:87045 dark).
public enum EncryptedOriginalText {
    /// The original is not in the answer.
    public static let leftOut: String = "Encrypted · original left out"
    /// The link that puts it in.
    public static let include: String = "Include unencrypted"
    /// The link that puts it in an encrypted answer.
    public static let includeEncrypted: String = "Include"
    /// The quick reply's row once it is in.
    public static let included: String = "Original included · not encrypted"
    /// What to look at when the original is out but its subject and files cannot be told.
    public static let checkRest: String = "Check the subject and attachments"
    /// The same when it may be in the text too.
    public static let checkAll: String = "Check the text, subject and attachments"
    /// The last part of the original's caption in the compose window.
    public static let notEncrypted: String = "not encrypted"
}

/// The decrypted original an answer was given, to be able to take all of it out again.
struct IncludedOriginal {
    /// What the core gave.
    let original: EncryptedOriginal
    /// The draft's attachments that came with it.
    let files: Set<UUID>
}

/// An answer to encrypted mail. One that goes out unencrypted starts without
/// the original, its files and its hidden subject; "Include unencrypted" puts
/// them in, "Remove" takes them out. In an encrypted answer the original is
/// quoted as in any other, and it goes when the lock is opened.
/// Both count as an addition while the core is asked, so a Send pressed
/// meanwhile waits and sends what the window then shows.
extension ComposeModel {
    /// The message this draft answers.
    private struct Answered: Equatable {
        /// The message.
        let messageID: UInt64
        /// Whether it is replied to or forwarded.
        let kind: AnswerKind
    }

    /// The message this draft forwards or replies to; `nil` for a new message.
    private var answered: Answered? {
        if let forwarded = forwardOf ?? draft.forwardOf {
            return Answered(messageID: forwarded, kind: .forward)
        }
        return draft.inReplyTo.map { Answered(messageID: $0, kind: .reply) }
    }

    /// Whether the original was left out because it was encrypted, and can
    /// be asked for: the message answered is still known.
    public var leavesOutEncryptedOriginal: Bool {
        draft.answersEncrypted && draft.quoted == nil && answered != nil
    }

    /// Whether the draft carries an original that was encrypted.
    public var sendsEncryptedOriginal: Bool {
        draft.answersEncrypted && draft.quoted != nil
    }

    /// Whether the draft carries an original that was encrypted and would go out unencrypted.
    public var exposesEncryptedOriginal: Bool {
        sendsEncryptedOriginal && !draft.encrypts
    }

    /// The link that puts the original in: it says "unencrypted" where that is so.
    public var includeOriginalTitle: String {
        draft.encrypts ? EncryptedOriginalText.includeEncrypted : EncryptedOriginalText.include
    }

    /// "Include unencrypted": put the original into the draft with its
    /// files, and its subject unless the user wrote another. A signature
    /// placed at the very end leaves the text, as the core adds it after the
    /// original. Nothing happens when by the time the core answers another
    /// choice was made about the original (`originalChoices`), also one that
    /// was taken back, or a readable answer goes to somebody it did not go to
    /// before: the original was not asked for then. An original that cannot
    /// be read or is too large is reported as a file is.
    public func includeEncryptedOriginal() async {
        guard acceptsEdits, leavesOutEncryptedOriginal, let answered else {
            return
        }
        beginAddition()
        defer { endAddition() }
        let choice: Int = originalChoices
        let audience: [String] = self.audience
        let read: Result<EncryptedOriginal, Error> = await readEncryptedOriginal(of: answered)
        guard await handOffEnded(), leavesOutEncryptedOriginal, self.answered == answered, originalChoices == choice,
            draft.encrypts || self.audience.allSatisfy({ isIn(audience, $0) })
        else {
            return
        }
        switch read {
        case .failure(let error):
            additionFailed("Could not include the original: \(ErrorText.describe(error))")
        case .success(let original):
            // Files of it that an earlier removal could not tell: they are known now.
            let left: Set<UUID> = draft.mayHoldOriginal
                ? QuickReplyModel.originalAttachments(among: draft.attachments, from: original.attachments) : []
            let incoming: [IncomingFile] = original.attachments.map {
                IncomingFile(filename: $0.filename, mime: $0.mime, data: $0.data)
            }
            guard admit(incoming, replacing: left) else {
                return
            }
            let files: [ComposeAttachment] = original.attachments.map(ComposeAttachment.init(file:))
            var updated: ComposeDraft = draft
            updated.attachments.removeAll { left.contains($0.id) }
            // Other files may be from another message, or from a forward of this one, which has more.
            let isAllKnown: Bool = answered.kind == .forward && filesLeftOf == answered.messageID
            updated.mayHoldOriginal = updated.mayHoldOriginal
                && (updated.encrypts || (!isAllKnown && !updated.attachments.isEmpty))
            updated.quoted = original.quoted
            updated.attachments += files
            if updated.subject == original.withheldSubject {
                updated.subject = original.subject
            }
            includedOriginal = IncludedOriginal(original: original, files: Set(files.map(\.id)))
            draft = placingSignatureAgain(in: updated)
        }
    }

    /// "Remove" on an original that was encrypted: take it out of the draft
    /// with its files, and its subject unless the user wrote another. For a
    /// draft opened again the core is asked what came with the original;
    /// when it cannot say, or the message answered is gone, the original
    /// goes, a note asks to check the rest, and the draft is marked as one
    /// that may hold parts of it, also when it is not encrypted. Nothing happens when another
    /// choice was made about the original while the core was asked.
    ///
    /// - Parameter openingLock: Whether the message stops being encrypted by
    ///   the same change, so it is never unencrypted with the original in
    ///   it. It stays encrypted while the rest is to be checked.
    public func removeEncryptedOriginal(openingLock: Bool = false) async {
        guard acceptsEdits, sendsEncryptedOriginal else {
            return
        }
        beginAddition()
        defer { endAddition() }
        originalChoices += 1
        let choice: Int = originalChoices
        if includedOriginal == nil, let answered {
            let read: Result<EncryptedOriginal, Error> = await readEncryptedOriginal(of: answered)
            guard await handOffEnded(), sendsEncryptedOriginal, self.answered == answered, originalChoices == choice else {
                return
            }
            if case .success(let original) = read {
                recognizeIncludedOriginal(original)
            }
        }
        let included: IncludedOriginal? = includedOriginal
        var updated: ComposeDraft = draft.removingQuoted()
        if let included {
            updated.attachments.removeAll { included.files.contains($0.id) }
            if updated.subject == included.original.subject {
                updated.subject = included.original.withheldSubject
            }
        }
        if included == nil {
            noteFilesLeft(of: answered?.messageID)
            updated.mayHoldOriginal = true
        } else if openingLock, !updated.mayHoldOriginal {
            updated.encrypts = false
        }
        includedOriginal = nil
        quotedRendering = nil
        draft = placingSignatureAgain(in: updated)
        refreshSizeNotice()
        if included == nil {
            wasAskedToCheck = true
            additionFailed(EncryptedOriginalText.checkRest)
        } else if openingLock, draft.encrypts {
            openLock()
        }
    }

    /// An original goes and its files stay, as they are not known. Call it
    /// before the draft is marked.
    ///
    /// - Parameter messageID: The message it is from, if known.
    func noteFilesLeft(of messageID: UInt64?) {
        filesLeftOf = draft.mayHoldOriginal && filesLeftOf != messageID ? nil : messageID
    }

    /// Open the lock of a draft that carries no original apart from its
    /// text. One that may hold parts of an encrypted original all the same
    /// stays locked the first time, and the user is asked to check it: to
    /// open the lock after that is to approve what is in it, for those it
    /// goes to now. Files stay marked: they are checked anew before a quick
    /// reply takes them to somebody else (`QuickReplyModel.approvesFiles`).
    func openLock() {
        guard !draft.mayHoldOriginal || wasAskedToCheck else {
            wasAskedToCheck = true
            additionFailed(EncryptedOriginalText.checkAll)
            return
        }
        var updated: ComposeDraft = draft
        updated.encrypts = false
        updated.mayHoldOriginal = updated.mayHoldOriginal && !updated.attachments.isEmpty
        draft = updated
    }

    /// Everyone the draft goes to, in To, Cc and Bcc.
    private var audience: [String] {
        [draft.to, draft.cc, draft.bcc].flatMap { AddressList.parse($0).addresses }
    }

    /// Whether an address is one of some others.
    ///
    /// - Parameters:
    ///   - addresses: The others.
    ///   - address: The address.
    /// - Returns: `true` when mail to it goes to one of their mailboxes.
    private func isIn(_ addresses: [String], _ address: String) -> Bool {
        addresses.contains { SenderAddresses.same($0, address) }
    }

    /// Tell which attachments of a draft opened again came with the
    /// original it carries (`QuickReplyModel.originalAttachments`).
    ///
    /// - Parameter original: What the core says the original comes with.
    func recognizeIncludedOriginal(_ original: EncryptedOriginal) {
        includedOriginal = IncludedOriginal(
            original: original,
            files: QuickReplyModel.originalAttachments(among: draft.attachments, from: original.attachments))
    }

    /// Ask the core, off the main thread, for what an answer leaves out.
    ///
    /// - Parameter answered: The message answered.
    /// - Returns: The original, or why there is none.
    private func readEncryptedOriginal(of answered: Answered) async -> Result<EncryptedOriginal, Error> {
        let service: MailService = mailService
        do {
            let original: EncryptedOriginal? = try await Background.run {
                try service.encryptedOriginal(messageId: answered.messageID, kind: answered.kind)
            }
            return original.map(Result.success)
                ?? .failure(RimuError.NotFound(message: "the message can't be decrypted"))
        } catch {
            return .failure(error)
        }
    }

    /// A draft whose original was just put in or taken out, with the
    /// signature where it belongs now: placed at the very end it is part of
    /// the text only while there is no original apart from it.
    ///
    /// - Parameter updated: The changed draft; `draft` is still the one before.
    /// - Returns: The draft to continue with.
    private func placingSignatureAgain(in updated: ComposeDraft) -> ComposeDraft {
        let old: DraftSignature = writtenSignature
        let new: DraftSignature = account?.draftSignature(for: updated.textKind, adds: addsSignature) ?? .none
        guard old != new else {
            return updated
        }
        var updated: ComposeDraft = updated
        updated.markdown = ComposeDraft.addingSignature(
            new, to: ComposeDraft.removingSignature(old, from: updated.markdown), kind: updated.textKind)
        return updated
    }
}
