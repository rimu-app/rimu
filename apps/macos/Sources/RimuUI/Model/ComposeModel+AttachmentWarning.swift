import Foundation

/// The missing attachment warning of a draft: what it checks and when.
extension ComposeModel {
    /// What the check reads now: the subject, the text (a quick reply's own
    /// text, else the whole Markdown with the account's signature named so
    /// the core can leave it out) and whether a file is attached.
    var attachmentCheckInput: AttachmentCheckInput {
        if let own = attachmentWarning.ownText?() {
            return AttachmentCheckInput(
                subject: draft.subject, text: own, signature: nil, hasFile: draft.hasAttachedFile, isOwnText: true,
                subjectIsOwn: draft.kind == .new)
        }
        let signature: String = writtenSignature.text
        return AttachmentCheckInput(
            subject: draft.subject, text: draft.markdown,
            signature: signature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : signature,
            hasFile: draft.hasAttachedFile, subjectIsOwn: draft.kind == .new)
    }

    /// After a change of the draft: a change of the text, subject or files
    /// ends a refusal and checks again after the debounce (other changes,
    /// such as recipients, leave the warning as it is).
    ///
    /// - Parameter old: The draft before the change.
    func attachmentDraftChanged(from old: ComposeDraft) {
        // Byte for byte, as the check reads them (`AttachmentCheckInput`).
        guard ExactText(text: old.subject) != ExactText(text: draft.subject)
            || ExactText(text: old.markdown) != ExactText(text: draft.markdown)
            || old.attachments.map(\.id) != draft.attachments.map(\.id)
        else {
            return
        }
        attachmentWarning.draftChanged(hasFile: draft.hasAttachedFile, service: mailService) { [weak self] in
            self?.attachmentCheckInput
        }
    }

    /// Check the draft after the debounce, keeping a refusal (a draft that
    /// just opened, the setting switched on).
    public func checkAttachmentsSoon() {
        attachmentWarning.schedule(hasFile: draft.hasAttachedFile, service: mailService) { [weak self] in
            self?.attachmentCheckInput
        }
    }

    /// Decide a Send against the missing attachment warning.
    ///
    /// - Parameter scheduled: The Send Later time picked, or `nil` for Send.
    /// - Returns: Whether to queue the message, and when.
    func attachmentDecision(scheduled: Date?) async -> AttachmentSendDecision {
        await attachmentWarning.decide(scheduled: scheduled, input: { attachmentCheckInput }, service: mailService)
    }
}
