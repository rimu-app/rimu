import CoreGraphics
import Foundation
import RimuCore

/// Folder and label management from the sidebar (Figma "35 · Folder
/// management"): the rows' right-click menu, naming a new folder or
/// renaming one in place, deleting one (at once when it is empty, else
/// after the confirmation), the toasts with their undo, and the failure
/// notices. Everything needs the account's server.
extension AppModel {
    // MARK: Availability

    /// Whether folders of an account can be created, renamed or deleted now.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: `false` while something is in the way (`folderChangeBlock(accountID:)`), and for an account that is gone.
    public func canManageFolders(accountID: Int64) -> Bool {
        sidebar.accounts.contains { $0.id == accountID } && folderChangeBlock(accountID: accountID) == nil
    }

    /// What is in the way of changing an account's folders. Only this
    /// account counts, not whether others are offline: whether it can sync
    /// and its sign-in was accepted, its last sync round and delivery pass
    /// reached the server, and its live connection is not down.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The reason, or `nil` when its folders can be changed.
    func folderChangeBlock(accountID: Int64) -> FolderChangeBlock? {
        if let folderBlockForSnapshot {
            return folderBlockForSnapshot
        }
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }) else {
            return nil
        }
        // Without servers there is nothing to reach: signing in sets them.
        guard account.canSync else {
            return .signIn
        }
        let deliveryOffline: Bool = outbox.snapshot?.offline ?? delivery.offlineAccounts.contains(accountID)
        switch accountStatus(accountID) {
        case .signInExpired:
            return .signIn
        case .offline:
            return .offline
        case .syncing, .syncedJustNow, .syncedMinutes, .syncedHours, .syncedYesterday, .syncedOn, .notSyncedYet,
            .syncFailed:
            return deliveryOffline ? .offline : nil
        }
    }

    // MARK: The menu

    /// The lines of a sidebar row's menu: what acts on its mail
    /// (`mailboxMenuEntries(for:)`), then what acts on the folder.
    ///
    /// - Parameter subject: The row.
    /// - Returns: The lines; empty when the row has no menu (it is gone).
    public func folderMenuEntries(for subject: FolderMenuSubject) -> [RowMenuEntry] {
        guard let section = sidebar.sections.first(where: { $0.id == subject.accountID }) else {
            return []
        }
        switch subject {
        case .folder(_, let mailboxID):
            guard section.folders.contains(where: { $0.id == mailboxID }) else {
                return []
            }
        case .role(_, let mailboxID):
            guard section.items.contains(where: { $0.id == mailboxID }) else {
                return []
            }
        case .labelGroup, .folderList, .account:
            break
        }
        return RowMenu.sidebar(
            mailbox: mailboxMenuEntries(for: .folder(subject)),
            folder: RowMenu.folder(
                subject.kind, usesLabels: section.account.usesLabels, account: section.name,
                block: folderChangeBlock(accountID: section.id), hasOwnOrder: !sidebar.order(of: section.id).isEmpty))
    }

    /// A right-click on a sidebar row with the folder menu: open it at the
    /// click (the row is not selected), or close the open menu when the row has none.
    ///
    /// - Parameters:
    ///   - subject: The row.
    ///   - point: The click, in the window's coordinates (top-left origin).
    public func openFolderMenu(_ subject: FolderMenuSubject, at point: CGPoint) {
        openSidebarMenu(.folder(subject), entries: folderMenuEntries(for: subject), at: point)
    }

    /// Carry out a folder menu item (the menu is already closed).
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - subject: The row it was chosen for.
    func chooseFolderMenu(_ item: RowMenuItem, on subject: FolderMenuSubject) async {
        switch item {
        case .newLabelInside, .newFolderInside, .newLabel, .newFolder:
            beginNewFolder(in: subject)
        case .renameFolder:
            beginRenameFolder(subject)
        case .moveFolder:
            openFolderMovePicker(for: subject)
        case .sortLabels:
            sortLabels(accountID: subject.accountID)
        case .deleteFolder:
            await deleteFolder(subject)
        case .tryAgain:
            await receiveMail(for: subject.accountID)
        case .signInAgain:
            beginSignInFix(for: subject.accountID)
        case .reply, .replyAll, .forward, .openInNewTab, .openInWindow, .markRead, .markUnread, .star, .unstar,
            .archive, .trash, .spam, .notSpam, .snooze, .unsnooze, .move, .label, .cancelSend, .print,
            .saveMessage, .showHeaders, .showRawMessage, .markAllRead, .emptyTrash, .deleteForGood,
            .renameSavedSearch, .removeSavedSearch, .blockSender, .unblockSender:
            return
        }
    }

    // MARK: Naming

    /// Open the name field for a new folder or label inside a row (at the
    /// top of the account's list for its header or its row), opening the
    /// account, its list and the parent so the field shows under the parent.
    ///
    /// - Parameter subject: The row the new folder goes inside.
    public func beginNewFolder(in subject: FolderMenuSubject) {
        guard let section = sidebar.sections.first(where: { $0.id == subject.accountID }) else {
            return
        }
        let delimiter: Character = LabelTree.delimiter(of: section.folders)
        let parent: FolderParent?
        switch subject {
        case .folder(_, let mailboxID):
            guard let mailbox = section.folders.first(where: { $0.id == mailboxID }) else {
                return
            }
            let path: String = MailboxOrdering.folderTitle(of: mailbox.name)
            parent = .folder(mailboxID: mailboxID, path: path)
            sidebar.reveal(labelPath: path, account: section.id, delimiter: delimiter)
        case .role(_, let mailboxID):
            parent = .role(mailboxID: mailboxID)
            sidebar.reveal(labelPath: nil, account: section.id, delimiter: delimiter)
        case .labelGroup:
            // Its menu has no folder lines: the server has no folder there to put one inside.
            return
        case .folderList, .account:
            parent = nil
            sidebar.reveal(labelPath: nil, account: section.id, delimiter: delimiter)
        }
        rowMenu = nil
        savedSearches.cancelEdit()
        folderEdit.beginNew(accountID: section.id, parent: parent, isLabel: section.account.usesLabels)
        sidebarRevealRequest += 1
    }

    /// The + of an account's "Labels" or "Folders" header: name a new folder
    /// at the top level; while the account's folders can't be changed, open
    /// the header's menu instead, or close it when it is open. Behind a
    /// question nothing happens.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - menuPoint: Where the menu goes, in the window's coordinates (top-left origin).
    public func pressNewFolder(accountID: Int64, menuPoint: CGPoint) {
        guard acceptsClick(in: mainWindow) else {
            return
        }
        let header: FolderMenuSubject = .folderList(accountID: accountID)
        if canManageFolders(accountID: accountID) {
            beginNewFolder(in: header)
        } else if rowMenuRing == .folder(header) {
            rowMenu = nil
        } else {
            openFolderMenu(header, at: menuPoint)
        }
    }

    /// Open the name field on a folder's own row, holding its own name.
    ///
    /// - Parameter subject: The folder's row; other rows cannot be renamed.
    public func beginRenameFolder(_ subject: FolderMenuSubject) {
        guard case .folder(let accountID, let mailboxID) = subject,
            let section = sidebar.sections.first(where: { $0.id == accountID }),
            let mailbox = section.folders.first(where: { $0.id == mailboxID })
        else {
            return
        }
        rowMenu = nil
        savedSearches.cancelEdit()
        folderEdit.beginRename(
            accountID: accountID, mailboxID: mailboxID, path: MailboxOrdering.folderTitle(of: mailbox.name),
            name: MailboxOrdering.leafName(of: mailbox), isLabel: section.account.usesLabels)
    }

    /// Esc in the name field: close it; nothing is created or renamed.
    public func cancelFolderEdit() {
        guard folderEdit.edit != nil else {
            return
        }
        folderEdit.cancel()
        focusRequest = .list
    }

    /// Return in the name field (or the field losing the keyboard): create
    /// or rename on the server, then show it with a toast offering Undo. An
    /// empty name, or the same name, closes the field and does nothing; a
    /// refusal leaves the rows as they were and says why in a notice.
    public func commitFolderEdit() async {
        guard folderEdit.edit != nil else {
            return
        }
        let commit: FolderEditCommit? = folderEdit.finish()
        focusRequest = .list
        guard let commit else {
            return
        }
        switch commit {
        case .create(let accountID, let parent, let name, let isLabel):
            await createFolder(named: name, in: parent, accountID: accountID, isLabel: isLabel)
        case .rename(let accountID, let mailboxID, let path, let from, let to, let isLabel):
            await renameFolder(mailboxID, path: path, from: from, to: to, accountID: accountID, isLabel: isLabel)
        }
    }

    /// Create a folder and offer to take it back. A parent that is no
    /// longer listed in the account is refused before anything is sent
    /// ("Create failed: mailbox not found").
    ///
    /// - Parameters:
    ///   - name: Its own name.
    ///   - parent: The row it goes inside, or `nil` for the top level.
    ///   - accountID: The account.
    ///   - isLabel: Whether the account has labels (Gmail).
    private func createFolder(named name: String, in parent: FolderParent?, accountID: Int64, isLabel: Bool) async {
        let parentID: Int64? = parent?.mailboxID
        do {
            if let parentID {
                try requireFolder(parentID, accountID: accountID)
            }
            let created: MailboxInfo = try await withFolderSecret(accountID) { service, secret in
                try service.createMailboxIn(accountId: accountID, secret: secret, parentId: parentID, name: name)
            }
            await sidebar.load()
            let shown: String = MailboxOrdering.leafName(of: created)
            undo.present(
                UndoOffer(
                    kind: .folderCreated(accountID: accountID, mailboxID: created.id, name: shown, isLabel: isLabel),
                    label: FolderDeleteText.created(shown, isLabel: isLabel), accountID: accountID))
        } catch {
            showFailure(FolderDeleteText.failed(.create, reason: ErrorText.describe(error)))
        }
    }

    /// Rename a folder, carrying its closed state, its subfolders' and the
    /// selection of a parent that is not a folder of its own to the new
    /// path, and offer to take it back. Saved searches are read again: the
    /// core rewrites those that name it. A folder no longer listed at its
    /// path in the account is refused before anything is sent ("Rename
    /// failed: mailbox not found").
    ///
    /// - Parameters:
    ///   - mailboxID: The folder (its id stays).
    ///   - path: Its path before the rename.
    ///   - from: Its own name before.
    ///   - to: Its new own name.
    ///   - accountID: The account.
    ///   - isLabel: Whether the account has labels (Gmail).
    private func renameFolder(
        _ mailboxID: Int64, path: String, from: String, to: String, accountID: Int64, isLabel: Bool
    ) async {
        do {
            try requireFolder(mailboxID, accountID: accountID, path: path)
            let renamed: MailboxInfo = try await renameOnServer(mailboxID, accountID: accountID, to: to)
            let newPath: String = MailboxOrdering.folderTitle(of: renamed.name)
            followRename(from: path, to: newPath, accountID: accountID, delimiter: renamed.hierarchyDelimiter)
            await sidebar.load()
            sidebar.settleLabelOrder(leaving: path, account: accountID, delimiter: renamed.hierarchyDelimiter)
            await savedSearches.load()
            let shown: String = MailboxOrdering.leafName(of: renamed)
            undo.present(
                UndoOffer(
                    kind: .folderRenamed(accountID: accountID, mailboxID: mailboxID, path: newPath, from: from, to: shown),
                    label: FolderDeleteText.renamed(shown), accountID: accountID))
        } catch {
            showFailure(FolderDeleteText.failed(.rename, reason: ErrorText.describe(error)))
        }
    }

    /// Carry what the sidebar remembers by path across a rename or a move:
    /// the closed parents, the labels' order (`settleLabelOrder` ends that
    /// after the next load), and a selected parent that is not a folder of
    /// its own (a selected folder keeps its id and stays selected).
    ///
    /// - Parameters:
    ///   - oldPath: The folder's path before.
    ///   - newPath: Its path after.
    ///   - place: Its place in the new level; `nil` leaves it to the level's order.
    ///   - accountID: The account.
    ///   - delimiter: What joins the paths' parts.
    func followRename(
        from oldPath: String, to newPath: String, at place: LabelPlace? = nil, accountID: Int64, delimiter: Character
    ) {
        sidebar.moveCollapsedLabels(from: oldPath, to: newPath, account: accountID, delimiter: delimiter)
        sidebar.followLabelOrder(from: oldPath, to: newPath, at: place, account: accountID, delimiter: delimiter)
        guard case .labelGroup(let account, let path) = sidebar.selection, account == accountID,
            SidebarFolderPaths.isSelfOrDescendant(path, of: oldPath, delimiter: delimiter)
        else {
            return
        }
        let moved: String = SidebarFolderPaths.moved(path, from: oldPath, to: newPath, delimiter: delimiter)
        sidebar.select(.labelGroup(accountID: accountID, path: moved))
    }

    // MARK: Deleting

    /// "Delete…": an empty folder with no subfolders and no rule filing
    /// into it goes at once (the toast offers Undo); anything else opens the
    /// confirmation. Reading what it holds may fail: a notice says why.
    ///
    /// - Parameter subject: The folder's row; other rows cannot be deleted.
    public func deleteFolder(_ subject: FolderMenuSubject) async {
        guard case .folder(let accountID, let mailboxID) = subject,
            let section = sidebar.sections.first(where: { $0.id == accountID }),
            let mailbox = section.folders.first(where: { $0.id == mailboxID })
        else {
            return
        }
        rowMenu = nil
        let service: MailService = self.service
        let summary: FolderDeleteSummary
        let isWanted: Bool
        let window: MailWindow = mainWindow
        let question: UUID = questions.begin(in: window)
        do {
            summary = try await Background.run { try service.mailboxDeleteSummary(mailboxId: mailboxID) }
            isWanted = questions.end(question)
        } catch {
            questions.end(question)
            showFailure(FolderDeleteText.failed(.delete, reason: ErrorText.describe(error)))
            return
        }
        let request: FolderDeleteRequest = deleteRequest(for: mailbox, in: section, summary: summary)
        if summary.deletesWithoutAsking {
            await performFolderDelete(request, askedIn: window)
        } else if isWanted, folderDelete == nil {
            folderDelete = request
        }
    }

    /// The confirmation's "Delete".
    public func confirmFolderDelete() async {
        guard let request = folderDelete else {
            return
        }
        folderDelete = nil
        await performFolderDelete(request, askedIn: mainWindow)
    }

    /// The confirmation's "Cancel", Esc, or a click on the dimmed window: nothing is deleted.
    public func cancelFolderDelete() {
        folderDelete = nil
    }

    /// A key while the confirmation is open: Esc cancels; Return is taken
    /// and does nothing, so it never deletes; the arrows go on.
    ///
    /// - Parameter key: The key.
    /// - Returns: Whether the key was taken.
    func handleFolderDeleteKey(_ key: PaletteKey) -> Bool {
        switch key {
        case .close:
            cancelFolderDelete()
            return true
        case .run:
            return true
        case .up, .down:
            return false
        }
    }

    /// The request for a folder: its path and own name, and how Undo would make it again.
    ///
    /// - Parameters:
    ///   - mailbox: The folder.
    ///   - section: Its account.
    ///   - summary: What the delete takes with it.
    /// - Returns: The request.
    private func deleteRequest(
        for mailbox: MailboxInfo, in section: AccountSection, summary: FolderDeleteSummary
    ) -> FolderDeleteRequest {
        let delimiter: Character = LabelTree.delimiter(of: section.folders)
        let path: String = MailboxOrdering.folderTitle(of: mailbox.name)
        let name: String = MailboxOrdering.leafName(of: mailbox)
        let parentPath: String? = SidebarFolderPaths.parent(of: path, delimiter: delimiter)
        let parentID: Int64? = parentPath.flatMap { LabelTree.node(at: $0, in: LabelTree.build(section.folders))?.mailbox?.id }
        let restore: DeletedFolder = DeletedFolder(
            accountID: section.id, parentID: parentID, isTopLevel: parentPath == nil, serverName: mailbox.name,
            path: path, name: name, isLabel: section.account.usesLabels)
        return FolderDeleteRequest(
            accountID: section.id, mailboxID: mailbox.id, path: path, name: name, isLabel: section.account.usesLabels,
            summary: summary, restore: restore)
    }

    /// Delete a folder with everything under it, leave it if it was shown,
    /// and say so: with Undo when it held nothing, else without. When there
    /// is more in it by now than the request says, nothing is deleted and the
    /// confirmation asks with what is in it now. A folder that is no longer
    /// listed as the request remembers it (it went meanwhile) is not touched:
    /// the error toast says "Delete failed: mailbox not found".
    ///
    /// - Parameters:
    ///   - request: The folder.
    ///   - window: The main window as it was when the delete was asked for.
    private func performFolderDelete(_ request: FolderDeleteRequest, askedIn window: MailWindow) async {
        do {
            try requireFolder(request.mailboxID, accountID: request.accountID, path: request.path)
            let deletion: FolderDeletion = try await withFolderSecret(request.accountID) { service, secret in
                try service.deleteMailbox(
                    accountId: request.accountID, secret: secret, mailboxId: request.mailboxID, approved: request.summary)
            }
            switch deletion {
            case .deleted:
                break
            case .moreThanApproved(let summary):
                try await askAgain(toDelete: request, summary: summary, in: window)
                return
            }
        } catch {
            showFailure(FolderDeleteText.failed(.delete, reason: ErrorText.describe(error)))
            return
        }
        await leaveDeletedFolders()
        let label: String = FolderDeleteText.deleted(request.name, isLabel: request.isLabel)
        if request.summary.deletesWithoutAsking {
            undo.present(UndoOffer(kind: .folderDeleted(request.restore), label: label, accountID: request.accountID))
        } else {
            undo.announce(UndoOffer(kind: .done, label: label, accountID: request.accountID))
        }
    }

    /// Open the confirmation for a folder that holds more than was approved.
    /// The sidebar is read again first: the folder can have another name or
    /// place by now. Not while another question is open, nor once the window
    /// closed; the folder stays then.
    ///
    /// - Parameters:
    ///   - request: What was approved.
    ///   - summary: What the delete would take now.
    ///   - window: The main window as it was when the delete was asked for.
    /// - Throws: `RimuError.NotFound` when the folder is no longer listed.
    private func askAgain(
        toDelete request: FolderDeleteRequest, summary: FolderDeleteSummary, in window: MailWindow
    ) async throws {
        // A question of its own: the one the click was for is over.
        let asking: UUID = QuestionsAhead.$asked.withValue(nil) { questions.begin(in: window) }
        await sidebar.load()
        let isWanted: Bool = questions.end(asking) && window == mainWindow
        try requireFolder(request.mailboxID, accountID: request.accountID)
        guard isWanted, question(in: window) == nil,
            let section = sidebar.sections.first(where: { $0.id == request.accountID }),
            let mailbox = section.folders.first(where: { $0.id == request.mailboxID })
        else {
            return
        }
        folderDelete = deleteRequest(for: mailbox, in: section, summary: summary)
    }

    /// After folders were deleted: reload the sidebar, which hands the
    /// folders that went to `mailboxesVanished` (the name field, the
    /// confirmation, tabs, the selection and the rest let go of them, and the
    /// account's Inbox is shown when one of them was), then refresh the list
    /// when the selection stayed.
    func leaveDeletedFolders() async {
        let before: SidebarSelection? = sidebar.selection
        await sidebar.load()
        if sidebar.selection == before {
            await refreshAfterChange()
        }
    }

    // MARK: Undo

    /// Undo a create: delete the folder again; refused ("Delete failed:
    /// mailbox not found") when the account no longer lists it, and
    /// (`tooLateToUndo`) when there is something in it by now.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - mailboxID: The folder that was created.
    ///   - name: Its own name.
    ///   - isLabel: Whether the account has labels (Gmail).
    /// - Returns: Whether it was taken back; a notice says why not.
    func undoFolderCreated(accountID: Int64, mailboxID: Int64, name: String, isLabel: Bool) async -> Bool {
        do {
            try requireFolder(mailboxID, accountID: accountID)
            let asCreated: FolderDeleteSummary = FolderDeleteSummary(
                folderIDs: [mailboxID], conversations: 0, subfolders: [], rules: 0)
            let deletion: FolderDeletion = try await withFolderSecret(accountID) { service, secret in
                try service.deleteMailbox(accountId: accountID, secret: secret, mailboxId: mailboxID, approved: asCreated)
            }
            switch deletion {
            case .deleted:
                break
            case .moreThanApproved:
                notice = AppModel.tooLateToUndo
                await sidebar.load()
                return false
            }
        } catch {
            showFailure(FolderDeleteText.failed(.delete, reason: ErrorText.describe(error)))
            return false
        }
        await leaveDeletedFolders()
        if let error = sidebar.loadError {
            // The sidebar still lists it.
            notice = error
            return false
        }
        undoArrived()
        return true
    }

    /// Undo a rename: give the folder its old own name back; refused
    /// ("Rename failed: mailbox not found") when the account no longer lists
    /// it under its new own name `to`.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - mailboxID: The folder.
    ///   - path: Its path after the rename.
    ///   - from: Its own name before the rename.
    ///   - to: Its own name after it.
    func undoFolderRenamed(accountID: Int64, mailboxID: Int64, path: String, from: String, to: String) async {
        do {
            try requireFolder(mailboxID, accountID: accountID, name: to)
            let renamed: MailboxInfo = try await renameOnServer(mailboxID, accountID: accountID, to: from)
            followRename(
                from: path, to: MailboxOrdering.folderTitle(of: renamed.name), accountID: accountID,
                delimiter: renamed.hierarchyDelimiter)
            await sidebar.load()
            sidebar.settleLabelOrder(leaving: path, account: accountID, delimiter: renamed.hierarchyDelimiter)
            await savedSearches.load()
        } catch {
            showFailure(FolderDeleteText.failed(.rename, reason: ErrorText.describe(error)))
        }
    }

    /// Undo the delete of an empty folder: make it again in the same place;
    /// refused ("Create failed: mailbox not found") when its parent folder
    /// is no longer listed.
    ///
    /// - Parameter deleted: The folder.
    func undoFolderDeleted(_ deleted: DeletedFolder) async {
        do {
            if let parentID = deleted.parentID {
                try requireFolder(parentID, accountID: deleted.accountID)
            }
            if deleted.parentID != nil || deleted.isTopLevel {
                _ = try await withFolderSecret(deleted.accountID) { service, secret in
                    try service.createMailboxIn(
                        accountId: deleted.accountID, secret: secret, parentId: deleted.parentID, name: deleted.name)
                }
            } else {
                _ = try await withFolderSecret(deleted.accountID) { service, secret in
                    try service.createMailbox(accountId: deleted.accountID, secret: secret, name: deleted.serverName)
                }
            }
            await sidebar.load()
        } catch {
            showFailure(FolderDeleteText.failed(.create, reason: ErrorText.describe(error)))
        }
    }

    // MARK: Helpers

    /// Check that a folder the app still holds is the one the sidebar lists
    /// now: the same id in the same account, at the same path or with the
    /// same own name when the holder remembers them. Nothing is ever sent
    /// for a folder that went, even if its id were given to another one.
    ///
    /// - Parameters:
    ///   - mailboxID: The folder.
    ///   - accountID: The account it belonged to.
    ///   - path: Its path as remembered, or `nil` not to compare it.
    ///   - name: Its own name as remembered, or `nil` not to compare it.
    /// - Throws: `RimuError.NotFound` "mailbox not found", as the core says
    ///   for a missing mailbox, when it is not listed so.
    func requireFolder(_ mailboxID: Int64, accountID: Int64, path: String? = nil, name: String? = nil) throws {
        guard let mailbox = sidebar.mailbox(id: mailboxID), mailbox.accountId == accountID,
            path.map({ $0 == MailboxOrdering.folderTitle(of: mailbox.name) }) ?? true,
            name.map({ $0 == MailboxOrdering.leafName(of: mailbox) }) ?? true
        else {
            throw RimuError.NotFound(message: "mailbox not found")
        }
    }

    /// Rename a folder on the server, telling the sidebar before and after
    /// so its loads keep reading the folder's id (and those under it) as
    /// the same folders (`SidebarModel.expectRename`).
    ///
    /// - Parameters:
    ///   - mailboxID: The folder.
    ///   - accountID: The account.
    ///   - name: Its new own name.
    /// - Returns: The renamed mailbox.
    /// - Throws: The rename's error.
    private func renameOnServer(_ mailboxID: Int64, accountID: Int64, to name: String) async throws -> MailboxInfo {
        let token: UUID? = sidebar.mailbox(id: mailboxID).map { old in
            sidebar.expectRename(
                accountID: accountID, from: old.name,
                to: SidebarFolderPaths.renamed(old.name, to: name, delimiter: old.hierarchyDelimiter),
                delimiter: old.hierarchyDelimiter)
        }
        do {
            let renamed: MailboxInfo = try await withFolderSecret(accountID) { service, secret in
                try service.renameMailbox(accountId: accountID, secret: secret, mailboxId: mailboxID, name: name)
            }
            if let token {
                sidebar.finishRename(token, newName: renamed.name)
            }
            return renamed
        } catch {
            if let token {
                sidebar.finishRename(token, newName: nil)
            }
            throw error
        }
    }

    /// Run a folder call off the main thread with the account's secret.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - work: The call, given the service and the secret.
    /// - Returns: What the call returned.
    /// - Throws: The call's error, or `RimuError.Login` "no saved sign-in for <email>" without a secret.
    func withFolderSecret<T: Sendable>(
        _ accountID: Int64, _ work: @escaping @Sendable (MailService, String) throws -> T
    ) async throws -> T {
        guard let email = sidebar.accounts.first(where: { $0.id == accountID })?.email else {
            throw RimuError.NotFound(message: "the account is gone")
        }
        let service: MailService = self.service
        let secrets: SecretStore = self.secrets
        return try await Background.run {
            guard let secret = secrets.secret(for: email) else {
                throw RimuError.Login(message: "no saved sign-in for \(email)")
            }
            return try work(service, secret)
        }
    }
}
