import Foundation
import RimuCore

/// Folder management (create inside, rename, move, delete, what a delete takes):
/// each call forwards to the method of the same name on `Rimu`. The first
/// four talk to the mail server and block until it answers.
extension RimuMailService {
    /// Forwards to `Rimu.createMailboxIn(accountId:secret:parentId:name:)`.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - parentId: The parent mailbox, or `nil` for the top level.
    ///   - name: The new folder's own name.
    /// - Returns: The new mailbox.
    /// - Throws: `RimuError` when the name is refused or the server fails.
    public func createMailboxIn(accountId: Int64, secret: String, parentId: Int64?, name: String) throws -> MailboxInfo {
        try checkNetworkIsAllowed()
        return try core.createMailboxIn(accountId: accountId, secret: secret, parentId: parentId, name: name)
    }

    /// Forwards to `Rimu.renameMailbox(accountId:secret:mailboxId:name:)`,
    /// which also rewrites saved searches that name the folder.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - mailboxId: The folder.
    ///   - name: Its new own name.
    /// - Returns: The renamed mailbox.
    /// - Throws: `RimuError` when the folder is protected or busy, the name is refused, or the server fails.
    public func renameMailbox(accountId: Int64, secret: String, mailboxId: Int64, name: String) throws -> MailboxInfo {
        try checkNetworkIsAllowed()
        return try core.renameMailbox(accountId: accountId, secret: secret, mailboxId: mailboxId, name: name).mailbox
    }

    /// Forwards to `Rimu.moveMailbox(accountId:secret:mailboxId:parent:)`,
    /// which also rewrites saved searches that name the folder.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - mailboxId: The folder.
    ///   - parent: Where it goes.
    /// - Returns: The moved mailbox.
    /// - Throws: `RimuError` when the folder or the place is refused, or the server fails.
    public func moveMailbox(accountId: Int64, secret: String, mailboxId: Int64, parent: MoveParent) throws -> MailboxInfo {
        try checkNetworkIsAllowed()
        return try core.moveMailbox(accountId: accountId, secret: secret, mailboxId: mailboxId, parent: parent).mailbox
    }

    /// Forwards to `Rimu.deleteMailbox(accountId:secret:mailboxId:approved:)`,
    /// which deletes the folder and every folder under it, unless there is
    /// more than was approved.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - mailboxId: The folder.
    ///   - approved: What the user approved to lose with it.
    /// - Returns: What came of it.
    /// - Throws: `RimuError` when the folder is protected or busy, or the server fails.
    public func deleteMailbox(
        accountId: Int64, secret: String, mailboxId: Int64, approved: FolderDeleteSummary
    ) throws -> FolderDeletion {
        try checkNetworkIsAllowed()
        let deletion: MailboxDeletion = try core.deleteMailbox(
            accountId: accountId, secret: secret, mailboxId: mailboxId,
            approved: MailboxDeleteSummary(approved))
        switch deletion {
        case .deleted:
            return .deleted
        case .moreThanApproved(let summary):
            return .moreThanApproved(FolderDeleteSummary(summary))
        }
    }

    /// Forwards to `Rimu.mailboxDeleteSummary(mailboxId:)`, which reads the
    /// local store only.
    ///
    /// - Parameter mailboxId: The folder.
    /// - Returns: What a delete would take with it.
    /// - Throws: `RimuError.NotFound` for an unknown folder.
    public func mailboxDeleteSummary(mailboxId: Int64) throws -> FolderDeleteSummary {
        FolderDeleteSummary(try core.mailboxDeleteSummary(mailboxId: mailboxId))
    }
}

extension FolderDeleteSummary {
    /// Take the core's summary.
    ///
    /// - Parameter summary: The summary.
    init(_ summary: MailboxDeleteSummary) {
        self.init(
            folders: summary.folders.map { RimuUI.FolderToDelete(id: $0.id, uidValidity: $0.uidvalidity) },
            conversations: summary.conversations, subfolders: summary.subfolders,
            rules: summary.rules)
    }
}

extension MailboxDeleteSummary {
    /// Hand what the user approved back to the core.
    ///
    /// - Parameter summary: The summary.
    init(_ summary: FolderDeleteSummary) {
        self.init(
            folders: summary.folders.map { RimuCore.FolderToDelete(id: $0.id, uidvalidity: $0.uidValidity) },
            conversations: summary.conversations, subfolders: summary.subfolders, rules: summary.rules)
    }
}
