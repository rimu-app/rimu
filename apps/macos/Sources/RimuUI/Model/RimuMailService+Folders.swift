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

    /// Forwards to `Rimu.deleteMailbox(accountId:secret:mailboxId:)`, which
    /// deletes the folder and every folder under it.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - secret: Its password or refresh token.
    ///   - mailboxId: The folder.
    /// - Throws: `RimuError` when the folder is protected or busy, or the server fails.
    public func deleteMailbox(accountId: Int64, secret: String, mailboxId: Int64) throws {
        try checkNetworkIsAllowed()
        _ = try core.deleteMailbox(accountId: accountId, secret: secret, mailboxId: mailboxId)
    }

    /// Forwards to `Rimu.mailboxDeleteSummary(mailboxId:)`, which reads the
    /// local store only.
    ///
    /// - Parameter mailboxId: The folder.
    /// - Returns: What a delete would take with it.
    /// - Throws: `RimuError.NotFound` for an unknown folder.
    public func mailboxDeleteSummary(mailboxId: Int64) throws -> FolderDeleteSummary {
        let summary: MailboxDeleteSummary = try core.mailboxDeleteSummary(mailboxId: mailboxId)
        return FolderDeleteSummary(conversations: summary.conversations, subfolders: summary.subfolders, rules: summary.rules)
    }
}
