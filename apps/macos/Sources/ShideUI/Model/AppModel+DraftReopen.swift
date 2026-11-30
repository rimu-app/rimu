import Foundation
import ShideCore

/// Reopening draft messages in compose: a row of a Drafts mailbox, a "Draft"
/// child row of a conversation, or a draft in the reading pane opens its
/// saved draft (`draftForMessage`; a draft from another mail client is
/// turned into one first) instead of showing a read-only copy.
extension AppModel {
    /// Whether a message sits in a Drafts mailbox (the rule behind the "Draft" label).
    ///
    /// - Parameter message: The message.
    /// - Returns: `true` for a draft.
    func isDraft(_ message: MessageRow) -> Bool {
        message.mailboxId.flatMap { sidebar.mailbox(id: $0) }?.kind == .drafts
    }

    /// Open a list row the way a click or `o` does: a draft reopens in
    /// compose (the row is selected, the reading pane shows nothing);
    /// anything else, or a draft the core does not know, opens as before.
    ///
    /// - Parameter id: The list row.
    public func activate(_ id: UInt64) async {
        clearSelection()
        if let row = list.rows.first(where: { $0.id == id }), isDraft(row) {
            list.select(id)
            if await reopenDraft(row) {
                reader.clear()
                return
            }
        }
        await open(id)
    }

    /// Open a child row the way a click or `o` does: a "Draft" child reopens
    /// in compose (the child is selected); anything else opens as before.
    ///
    /// - Parameters:
    ///   - rowID: The conversation's list row.
    ///   - messageID: The message.
    public func activateChild(row rowID: UInt64, message messageID: UInt64) async {
        clearSelection()
        if let message = list.children(of: rowID).first(where: { $0.id == messageID }), isDraft(message) {
            list.selectChild(row: rowID, message: messageID)
            if await reopenDraft(message) {
                return
            }
        }
        await openChild(row: rowID, message: messageID)
    }

    /// For a click on a collapsed message of the conversation on screen:
    /// reopen it in compose when it is a draft.
    ///
    /// - Parameter id: The message.
    /// - Returns: `true` when compose opened (the message stays collapsed).
    func reopenIfDraft(_ id: UInt64) async -> Bool {
        guard let message = activeReader.state.messages.first(where: { $0.id == id }), !message.isExpanded,
            isDraft(message.message)
        else {
            return false
        }
        return await reopenDraft(message.message)
    }

    /// Ask the core for the saved draft of a draft message (off the main
    /// thread) and open it in compose; then refresh the drafts, the list and
    /// the open conversation (a converted server copy is hidden behind the
    /// local draft). A failure shows the existing notice.
    ///
    /// - Parameter message: The draft message.
    /// - Returns: `true` when compose opened; `false` to show the message as before.
    func reopenDraft(_ message: MessageRow) async -> Bool {
        let service: MailService = self.service
        let messageID: UInt64 = message.id
        let draftID: Int64?
        do {
            draftID = try await Background.run { try service.draftForMessage(messageId: messageID) }
        } catch {
            notice = "Could not open the draft: \(ErrorText.describe(error))"
            return false
        }
        guard let draftID else {
            return false
        }
        await openSavedDraft(draftID)
        await refreshDrafts()
        await refreshLive()
        return true
    }
}
