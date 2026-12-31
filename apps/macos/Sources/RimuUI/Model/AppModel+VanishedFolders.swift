import Foundation
import RimuCore

/// What the app does when a sidebar reload no longer lists folders it may
/// still hold (`VanishedMailboxes`): deleted in the app, deleted elsewhere
/// and retired by a sync, or listed under an id that now names another
/// folder. Everything that held one of them lets go, so nothing is shown
/// or done for a folder that is gone, and nothing reaches another folder
/// through its id.
extension AppModel {
    /// Let go of vanished folders: close the row menu, the name field, the
    /// delete confirmation and the Move or Label picker on them (or drop
    /// them from the picker and the command palette), drop undo offers that
    /// would act on them, forget them in the rule editor and the label
    /// chips, close tabs and windows of conversations opened from them, and
    /// show the account's Inbox (All inboxes when that is gone too) when the
    /// selection or the open conversation was in one. Otherwise the list is
    /// read again when it showed rows from one.
    ///
    /// - Parameter vanished: The folders, with the accounts that owned them.
    func mailboxesVanished(_ vanished: VanishedMailboxes) async {
        closeOverlays(on: vanished)
        undo.forget { $0.actsOn(vanished) }
        withdrawToastOfDroppedUndo()
        rules.editor?.dropMailboxes(vanished.ids)
        if labelsByThread.values.contains(where: { $0.contains(where: vanished.contains) }) {
            labelsByThread = labelsByThread.mapValues { $0.filter { !vanished.contains($0) } }
            labelRevision += 1
        }
        for tab in conversationTabs where tab.reader.state.row?.mailboxId.map(vanished.contains) == true {
            closeDetached(tab)
        }
        if let before = selectionBeforeSearch, let account = goneAccount(of: before, in: vanished) {
            selectionBeforeSearch = fallbackSelection(for: account)
        }
        if let target = replacementSelection(for: vanished) {
            rowMenu = nil
            await select(target, revealsMailboxTab: false)
        } else if list.rows.contains(where: { $0.mailboxId.map(vanished.contains) == true }) {
            await list.reload()
            if let row = list.selectedRow {
                reader.refresh(row)
            } else if reader.state.row != nil {
                reader.clear(isChoice: false)
            }
        }
    }

    /// Close or trim what is open on vanished folders: the sidebar row menu
    /// of one (or of an account that is gone), the name field renaming one
    /// or naming a folder inside one, the drag of one, the delete confirmation of one or of mail in one, the
    /// Move or Label picker of conversations in one or of a folder that went (other pickers drop
    /// them as destinations), and the palette's "Go to" entries for them.
    ///
    /// - Parameter vanished: The folders.
    private func closeOverlays(on vanished: VanishedMailboxes) {
        if case .folder(let subject) = rowMenu?.target, folderRowIsGone(subject, vanished) {
            rowMenu = nil
        }
        if let renamed = folderEdit.renamedID, vanished.contains(renamed) {
            folderEdit.cancel()
        } else if let parent = folderEdit.newRow?.parent, vanished.contains(parent.mailboxID) {
            folderEdit.cancel()
        } else if let edit = folderEdit.edit, !sidebar.sections.contains(where: { $0.id == edit.accountID }) {
            folderEdit.cancel()
        }
        if let request = folderDelete, vanished.contains(request.mailboxID) {
            folderDelete = nil
        }
        if let dragged = labelDrag.dragged, dragged.mailboxID.map(vanished.contains) == true {
            labelDrag.cancel()
        }
        for request in deletion.requests.values where request.plan.parts.contains(where: { vanished.contains($0.mailboxId) }) {
            deletion.end(request)
        }
        if let picker = movePicker {
            if picker.rows.contains(where: { $0.mailboxId.map(vanished.contains) == true })
                || picker.folder.map({ vanished.contains($0.mailboxID) }) == true
            {
                movePicker = nil
            } else {
                picker.removeDestinations(vanished.ids)
            }
        }
        if palette.isOpen {
            palette.removeEntries { entry in
                switch entry.action {
                case .goTo(.mailbox(let id)):
                    return vanished.contains(id)
                case .goTo(.labelGroup(let accountID, let path)):
                    return sidebar.labelGroupMailboxIDs(accountID: accountID, path: path).isEmpty
                case .markAllRead(.mailboxes(let ids)), .emptyTrash(.mailboxes(let ids)):
                    return ids.contains(where: vanished.contains)
                case .markAllRead(.smart), .emptyTrash(.smart), .goTo(.smart), .goTo(.outbox), .command, .listTemplates, .insertTemplate:
                    return false
                }
            }
        }
    }

    /// Whether a sidebar row with the folder menu is gone.
    ///
    /// - Parameters:
    ///   - subject: The row.
    ///   - vanished: The folders that went.
    /// - Returns: `true` for a vanished folder, or a row of an account no longer listed.
    private func folderRowIsGone(_ subject: FolderMenuSubject, _ vanished: VanishedMailboxes) -> Bool {
        switch subject {
        case .folder(_, let mailboxID), .role(_, let mailboxID):
            return vanished.contains(mailboxID)
        case .labelGroup(let accountID, let path):
            return sidebar.labelGroupMailboxIDs(accountID: accountID, path: path).isEmpty
        case .folderList(let accountID), .account(let accountID):
            return !sidebar.sections.contains { $0.id == accountID }
        }
    }

    /// The account whose folder a selection showed, when that folder (or
    /// every folder under a parent row) went.
    ///
    /// - Parameters:
    ///   - selection: The selection.
    ///   - vanished: The folders that went.
    /// - Returns: The account, or `nil` when the selection still stands.
    private func goneAccount(of selection: SidebarSelection, in vanished: VanishedMailboxes) -> Int64? {
        switch selection {
        case .mailbox(let id):
            return vanished.owners[id]
        case .labelGroup(let accountID, let path):
            let stillListed: Bool = !sidebar.labelGroupMailboxIDs(accountID: accountID, path: path).isEmpty
            return stillListed ? nil : accountID
        case .smart, .outbox:
            return nil
        }
    }

    /// The row to show instead of a vanished one: the account's Inbox, or
    /// the default selection (All inboxes) when the account or its Inbox is
    /// gone too.
    ///
    /// - Parameter accountID: The account the vanished row belonged to.
    /// - Returns: The row, or `nil` when there is no account left.
    private func fallbackSelection(for accountID: Int64) -> SidebarSelection? {
        if let inbox = sidebar.sections.first(where: { $0.id == accountID })?.inbox {
            return .mailbox(id: inbox.id)
        }
        return sidebar.defaultSelection
    }

    /// The row to show after folders went: the fallback when the selection
    /// was one of them, when the open conversation was opened from one, or
    /// when a parent row's list still reads one (it is shown again).
    ///
    /// - Parameter vanished: The folders that went.
    /// - Returns: The row to select, or `nil` to keep the selection.
    private func replacementSelection(for vanished: VanishedMailboxes) -> SidebarSelection? {
        if let selection = sidebar.selection, let account = goneAccount(of: selection, in: vanished) {
            return fallbackSelection(for: account)
        }
        if let open = reader.state.row?.mailboxId, let account = vanished.owners[open] {
            return fallbackSelection(for: account)
        }
        if case .labelGroup = sidebar.selection, case .mailboxes(let ids) = list.source,
            ids.contains(where: vanished.contains)
        {
            return sidebar.selection
        }
        return nil
    }
}

extension AppModel {
    /// Whether the mailbox a row's actions go through is still listed, so
    /// an action never goes through a folder that went (the core would
    /// change nothing for a conversation there, or reach another folder
    /// that took its id). Rows read before the sidebar's first load pass.
    ///
    /// - Parameter row: The row acted on.
    /// - Returns: `false` only for a row whose mailbox the loaded sidebar no longer lists.
    func actionMailboxIsListed(_ row: MessageRow) -> Bool {
        guard let mailboxID = row.mailboxId, sidebar.hasLoaded else {
            return true
        }
        return sidebar.mailbox(id: mailboxID) != nil
    }
}

extension UndoOffer {
    /// Whether undoing this offer would act on a vanished folder, so it can
    /// no longer be taken back: a folder created or renamed that went (undo
    /// would delete or rename whatever has its id now), a folder moved that
    /// went or whose earlier parent did, a deleted folder
    /// whose parent went (it would be made inside another folder), a
    /// removed rule that files mail into one that went (it would file into
    /// another folder). Moves, flags and batches are kept: the core drops a done
    /// action with its mailbox, so their undo reports "Too late to undo"
    /// without acting.
    ///
    /// - Parameter vanished: The folders that went.
    /// - Returns: `true` when the offer is to go.
    func actsOn(_ vanished: VanishedMailboxes) -> Bool {
        switch kind {
        case .folderCreated(_, let mailboxID, _, _), .folderRenamed(_, let mailboxID, _, _, _):
            return vanished.contains(mailboxID)
        case .folderMoved(let moved):
            return vanished.contains(moved.mailboxID) || moved.parentID.map(vanished.contains) ?? false
        case .folderDeleted(let deleted):
            return deleted.parentID.map(vanished.contains) ?? false
        case .ruleRemoved(let removed):
            return removed.rule.actions.contains { $0.mailboxId.map(vanished.contains) == true }
        case .move, .flag, .markedAllRead, .deletedForGood, .send, .remoteSender, .senderBlock, .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze,
            .scheduledSend, .done, .savedFiles, .copied, .templateRemoved, .senderAddress, .outgoingCancelled, .draftDiscarded, .themeRemoved,
            .savedSearchRemoved, .labelsSorted:
            return false
        }
    }
}
