import Foundation
import RimuCore

/// The drafts the core keeps without an account, since theirs was removed.
extension AppModel {
    /// Open a window for each draft without an account that no editor has
    /// had since the app started: those left when the app ended before they
    /// were saved in an account, or that came with a backup.
    func openLeftDrafts() async {
        let service: MailService = self.service
        guard let left = try? await Background.run({ try service.leftDrafts() }) else {
            return
        }
        for kept in left where !compose.hasKept(kept.draftId) {
            let draft: ComposeDraft = ComposeDraft(info: kept.draft)
            let editor: ComposeModel = makeComposeModel(draft, focus: .body)
            editor.countAsWritten()
            editor.takeKept(kept.draftId, holding: draft)
            showInWindow(editor)
        }
    }

    /// The saved drafts of an account whose text the user still has in an
    /// editor, so that they stay when the core deletes the account
    /// (`settleDrafts` keeps the same ones), and those the user chose to delete.
    ///
    /// - Parameters:
    ///   - accountID: The account to be removed.
    ///   - chosen: The user's choice for the drafts the dialog named.
    /// - Returns: The ids of both.
    func savedDrafts(of accountID: Int64, chosen: RemovedDrafts) -> (kept: [Int64], deleted: [Int64]) {
        let answered: [ComposeModel] = settings.namedDrafts.answered(for: accountID)
        let written: [ComposeModel] = settings.namedDrafts.written(for: accountID)
        var kept: Set<Int64> = []
        var deleted: Set<Int64> = []
        for editor in openDrafts + answered + written {
            let isNamed: Bool = answered.contains { $0 === editor }
            if isNamed, chosen == .delete, editor.draft.accountID == accountID {
                deleted.formUnion([editor.savedDraftID, editor.keptID].compactMap { $0 })
                continue
            }
            // One of another account by now, or being sent, is the user's too.
            let stays: Bool =
                editor.phase == .sending || isOpenDraft(editor)
                || ((isNamed || written.contains { $0 === editor } || editor.draft.accountID != accountID) && editor.isWorthKeeping)
            if stays, editor.isStored(inAccount: accountID), let id = editor.savedDraftID {
                kept.insert(id)
            }
        }
        return (kept.subtracting(deleted).sorted(), deleted.sorted())
    }

    /// The saved draft of an editor, when the core kept it without an
    /// account as it deleted the account.
    ///
    /// - Parameters:
    ///   - editor: The editor, before it is told of the removal.
    ///   - accountID: The removed account.
    /// - Returns: Its id, or `nil`.
    func leftDraft(of editor: ComposeModel, ofRemoved accountID: Int64) -> Int64? {
        guard let id = editor.savedDraftID, editor.isStored(inAccount: accountID), compose.isLeft(id) else {
            return nil
        }
        return id
    }

    /// Close an editor whose draft goes with its account, and let the core
    /// forget the copy it kept of it. When that fails the draft comes back
    /// at the next start, rather than being lost for one the user wanted.
    ///
    /// - Parameters:
    ///   - editor: The editor.
    ///   - accountID: The removed account.
    func abandon(_ editor: ComposeModel, ofRemoved accountID: Int64) async {
        editor.abandon()
        let service: MailService = self.service
        for id in [editor.keptID, leftDraft(of: editor, ofRemoved: accountID)].compactMap({ $0 }) {
            _ = try? await Background.run { try service.deleteDraft(draftId: id) }
        }
    }
}
