import Foundation
import RimuCore

/// The drafts a Remove dialog named, when their editors close before the
/// removal is over. Such a draft is only in the store then, and the core
/// deletes it with the account: to keep it, an editor has to hold it.
extension AppModel {
    /// Open the Remove dialog, or change what an open one asks, and hold the
    /// editors of the drafts it names.
    ///
    /// - Parameter request: What it asks.
    func ask(_ request: RemovalRequest) {
        let ids: Set<UUID> = Set(request.drafts.map(\.id))
        let named: [ComposeModel] = draftEditors(with: settings.namedEditors[request.accountID] ?? [])
            .filter { ids.contains($0.id) }
        settings.askToRemove(request, naming: named)
    }

    /// The editors of the open drafts and some that may have closed, each
    /// once, in the order they were made.
    ///
    /// - Parameter held: Editors held since they were open.
    /// - Returns: The editors.
    func draftEditors(with held: [ComposeModel] = []) -> [ComposeModel] {
        let all: [UUID: ComposeModel] = Dictionary((openDrafts + held).map { ($0.id, $0) }) { first, _ in first }
        return compose.inOrderMade(all)
    }

    /// Whether an editor is on screen, or kept by the app, with a draft in it
    /// that a removal asks about.
    ///
    /// - Parameter editor: The editor.
    /// - Returns: `false` for one that has closed and is only held.
    func isStillOpen(_ editor: ComposeModel) -> Bool {
        isOpenDraft(editor) && openDrafts.contains { $0 === editor }
    }

    /// Whether an editor that a dialog named has closed with its draft still
    /// saved. Not one whose draft was discarded, deleted from the list or
    /// sent, nor one whose draft is open in another editor.
    ///
    /// - Parameter editor: The editor.
    /// - Returns: `true` for a draft that is only in the store now.
    func isClosedDraft(_ editor: ComposeModel) -> Bool {
        guard !isStillOpen(editor), editor.isWorthKeeping, let id = editor.savedDraftID, !compose.isGone(id) else {
            return false
        }
        return self.editor(ofDraft: id) == nil
    }

    /// Read the saved drafts of closed editors into editors without a window,
    /// so that they go through the removal like the open ones. Read again,
    /// since another editor may have written a draft after its first closed.
    /// Opening such a draft meanwhile shows the new editor.
    ///
    /// - Parameters:
    ///   - editors: The closed editors (`isClosedDraft`).
    ///   - accountID: The account being removed; a draft that is another's by now is left alone.
    /// - Returns: The new editors, registered with the compose center.
    /// - Throws: The core's error when a draft cannot be read; one that is gone is not an error.
    func reopenWithoutWindow(_ editors: [ComposeModel], of accountID: Int64) async throws -> [ComposeModel] {
        let service: MailService = self.service
        var reopened: [ComposeModel] = []
        for closed in editors {
            guard let id = closed.savedDraftID else {
                continue
            }
            let info: DraftInfo
            do {
                info = try await Background.run { try service.loadDraft(draftId: id) }
            } catch RimuError.NotFound {
                continue
            } catch {
                letGo(of: reopened)
                throw error
            }
            guard info.accountId == accountID, isClosedDraft(closed) else {
                continue
            }
            let model: ComposeModel = makeComposeModel(ComposeDraft(info: info), focus: .body, savedDraftID: id)
            model.isCancelledMessage = closed.isCancelledMessage
            compose.keepUnsaved(model)
            reopened.append(model)
        }
        return reopened
    }

    /// Forget editors made by `reopenWithoutWindow(_:of:)` that hold nothing
    /// their saved drafts do not. One that has got a window stays.
    ///
    /// - Parameter editors: The editors.
    func letGo(of editors: [ComposeModel]) {
        editors.forEach { compose.forgetIfSettled($0.id) }
    }
}
