import Foundation
import RimuCore

/// Moving a label or folder into another one or to the top level of its
/// account (Figma "Folder levels"): the picker, the move on the server, its
/// toast with Undo and its failure.
extension AppModel {
    // MARK: The picker

    /// "Move…": open the picker of where a folder can go.
    ///
    /// - Parameter subject: The folder's row; other rows cannot be moved.
    func openFolderMovePicker(for subject: FolderMenuSubject) {
        guard case .folder(let accountID, let mailboxID) = subject, question(in: mainWindow) == nil,
            let index = sidebar.sections.firstIndex(where: { $0.id == accountID }),
            let mailbox = sidebar.sections[index].folders.first(where: { $0.id == mailboxID })
        else {
            return
        }
        let section: AccountSection = sidebar.sections[index]
        let folder: MovableFolder = MovableFolder(mailbox, in: section)
        rowMenu = nil
        movePicker = MovePickerModel(
            purpose: .folder(folder), rows: [], accountID: accountID, accountName: section.name, accountIndex: index,
            destinations: MovePicker.parents(for: folder, in: section), place: commandPlace(for: []))
    }

    // MARK: Moving

    /// Move a folder with everything inside it, open its new parent so its
    /// row shows, and offer to take the move back. The closed state of the
    /// parents under it, a selected parent that is no folder of its own and
    /// the saved searches follow; the selection stays. Moving it to where it
    /// is does nothing. A folder or parent that is no longer listed as
    /// remembered is refused before anything is sent ("Move failed: mailbox
    /// not found"), and after any failure everything is as it was.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - parentID: The folder it goes into, or `nil` for the top level.
    func moveFolder(_ folder: MovableFolder, into parentID: Int64?) async {
        do {
            try requireFolder(folder.mailboxID, accountID: folder.accountID, path: folder.path)
            if let parentID {
                try requireFolder(parentID, accountID: folder.accountID)
            }
            guard let mailbox = sidebar.mailbox(id: folder.mailboxID) else {
                return
            }
            let delimiter: Character = mailbox.hierarchyDelimiter
            let parent: MailboxInfo? = parentID.flatMap(sidebar.mailbox(id:))
            let oldParentPath: String? = SidebarFolderPaths.parent(of: folder.path, delimiter: delimiter)
            guard oldParentPath != parent.map({ MailboxOrdering.folderTitle(of: $0.name) }) else {
                return
            }
            let from: MoveParent = currentParent(of: mailbox, path: oldParentPath)
            let newPath: String = try await carryMove(
                mailbox, path: folder.path, to: parentID.map(MoveParent.mailbox(id:)) ?? .topLevel)
            let moved: MovedFolder = MovedFolder(
                accountID: folder.accountID, mailboxID: folder.mailboxID, path: newPath, isLabel: folder.isLabel, from: from)
            undo.present(
                UndoOffer(
                    kind: .folderMoved(moved),
                    label: FolderDeleteText.moved(folder.name, into: parent.map(MailboxOrdering.leafName(of:))),
                    accountID: folder.accountID))
        } catch {
            showFailure(FolderDeleteText.moveFailed(error, isLabel: folder.isLabel))
        }
    }

    /// Undo a move: move the folder back to where it was; refused ("Move
    /// failed: mailbox not found") when the account no longer lists it where
    /// the move put it.
    ///
    /// - Parameter moved: The folder.
    func undoFolderMoved(_ moved: MovedFolder) async {
        do {
            try requireFolder(moved.mailboxID, accountID: moved.accountID, path: moved.path)
            if let parentID = moved.parentID {
                try requireFolder(parentID, accountID: moved.accountID)
            }
            guard let mailbox = sidebar.mailbox(id: moved.mailboxID) else {
                return
            }
            _ = try await carryMove(mailbox, path: moved.path, to: moved.from)
        } catch {
            showFailure(FolderDeleteText.moveFailed(error, isLabel: moved.isLabel))
        }
    }

    // MARK: Helpers

    /// Where a folder is now, so Undo can put it back there: inside a folder,
    /// inside a parent that is no folder of its own (by its server name), or
    /// at the top level.
    ///
    /// - Parameters:
    ///   - mailbox: The folder.
    ///   - parentPath: Its parent's path, or `nil` at the top level.
    /// - Returns: The place.
    private func currentParent(of mailbox: MailboxInfo, path parentPath: String?) -> MoveParent {
        guard let parentPath, let name = SidebarFolderPaths.parent(of: mailbox.name, delimiter: mailbox.hierarchyDelimiter)
        else {
            return .topLevel
        }
        let folders: [MailboxInfo] = sidebar.sections.first { $0.id == mailbox.accountId }?.folders ?? []
        if let parent = folders.first(where: { MailboxOrdering.folderTitle(of: $0.name) == parentPath }) {
            return .mailbox(id: parent.id)
        }
        return .named(name: name)
    }

    /// Move a folder on the server and let the sidebar follow: what it
    /// remembers by path, the new parent open, its rows and the saved
    /// searches read again.
    ///
    /// - Parameters:
    ///   - mailbox: The folder as it is listed now.
    ///   - path: Its path now.
    ///   - parent: Where it goes.
    /// - Returns: Its new path.
    /// - Throws: The move's error; nothing changed then.
    private func carryMove(_ mailbox: MailboxInfo, path: String, to parent: MoveParent) async throws -> String {
        let accountID: Int64 = mailbox.accountId
        let moved: MailboxInfo = try await moveOnServer(mailbox, to: parent)
        let delimiter: Character = moved.hierarchyDelimiter
        let newPath: String = MailboxOrdering.folderTitle(of: moved.name)
        followRename(from: path, to: newPath, accountID: accountID, delimiter: delimiter)
        sidebar.reveal(
            labelPath: SidebarFolderPaths.parent(of: newPath, delimiter: delimiter), account: accountID, delimiter: delimiter)
        await sidebar.load()
        await savedSearches.load()
        return newPath
    }

    /// Move a folder on the server, telling the sidebar before and after so
    /// its loads keep reading the folder's id (and those under it) as the
    /// same folders (`SidebarModel.expectRename`).
    ///
    /// - Parameters:
    ///   - mailbox: The folder as it is listed now.
    ///   - parent: Where it goes.
    /// - Returns: The moved mailbox.
    /// - Throws: The move's error.
    private func moveOnServer(_ mailbox: MailboxInfo, to parent: MoveParent) async throws -> MailboxInfo {
        let parentName: String?
        switch parent {
        case .topLevel:
            parentName = nil
        case .mailbox(let id):
            parentName = sidebar.mailbox(id: id)?.name
        case .named(let name):
            parentName = name
        }
        let delimiter: Character = mailbox.hierarchyDelimiter
        let name: String = MailboxOrdering.leafName(of: mailbox)
        let accountID: Int64 = mailbox.accountId
        let mailboxID: Int64 = mailbox.id
        let token: UUID = sidebar.expectRename(
            accountID: accountID, from: mailbox.name, to: parentName.map { "\($0)\(delimiter)\(name)" } ?? name,
            delimiter: delimiter)
        do {
            let moved: MailboxInfo = try await withFolderSecret(accountID) { service, secret in
                try service.moveMailbox(accountId: accountID, secret: secret, mailboxId: mailboxID, parent: parent)
            }
            sidebar.finishRename(token, newName: moved.name)
            return moved
        } catch {
            sidebar.finishRename(token, newName: nil)
            throw error
        }
    }
}
