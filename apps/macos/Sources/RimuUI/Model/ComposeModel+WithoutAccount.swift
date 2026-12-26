import Foundation
import RimuCore

/// A draft whose account was removed. The core keeps its text and files
/// without an account until they are saved in one, sent or thrown away; it
/// lets go of them in that same step, so the draft is never in two places
/// and never in none.
extension ComposeModel {
    /// Whether the draft has no account and the core holds all that the
    /// editor does: the next start opens it again.
    var isKeptWithoutAccount: Bool {
        account == nil && keptID != nil && keptContent == draft && phase == .editing && !isAdding
    }

    /// Whether the user emptied a draft without an account: there is nothing
    /// left to save. Also when they chose an account for it meanwhile that
    /// has not saved it yet.
    var isEmptiedWithoutAccount: Bool {
        savedDraftID == nil && (account == nil || wasKept) && draft.holdsNothing
    }

    /// Go on with a draft without an account that the core holds.
    ///
    /// - Parameters:
    ///   - id: Its id in the core.
    ///   - content: What the core holds; `nil` when that may be older than the editor's text.
    func takeKept(_ id: Int64, holding content: ComposeDraft?) {
        keptID = id
        keptContent = content
        wasKept = true
        onKept?(id)
    }

    /// Let all that the draft holds count as written by the user.
    func countAsWritten() {
        initialDraft = ComposeDraft(accountID: draft.accountID, to: "", subject: "", markdown: "")
    }

    /// The core let go of the draft it held without an account: it was
    /// saved, sent or thrown away.
    func letGoOfKept() {
        if let id = keptID {
            onDraftGone?(id)
        }
        keptID = nil
        keptContent = nil
    }

    /// Store the draft without an account, after any save already running.
    func keepWithoutAccount() async {
        beginWork(.saving)
        defer { endWork(.saving) }
        let previous: Task<Void, Never>? = saveChain
        let chain: Task<Void, Never> = Task { @MainActor [weak self] in
            await previous?.value
            await self?.storeWithoutAccount()
        }
        saveChain = chain
        await chain.value
    }

    /// Write what the editor holds to the draft the core keeps without an
    /// account, or to a new one, unless that has it already. For use in the
    /// chain of saves. A failure changes nothing: the editor still holds the
    /// text, and a quit asks about it.
    func storeWithoutAccount() async {
        guard !isDiscarded, keptID == nil || keptContent != draft else {
            return
        }
        let service: MailService = mailService
        let writing: ComposeDraft = draft
        var info: DraftInfo = writing.info()
        info.forwardOf = forwardOf ?? info.forwardOf
        let record: DraftInfo = info
        let id: Int64? = keptID
        guard let kept = try? await Background.run({ try service.keepLeftDraft(draftId: id, draft: record) }) else {
            return
        }
        keptID = kept
        keptContent = writing
        wasKept = true
        onKept?(kept)
    }
}
