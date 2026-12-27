import Foundation

/// One folder a delete would take, and which mailbox it was then.
public struct FolderToDelete: Equatable, Sendable {
    /// The folder.
    public let id: Int64
    /// The number the server gave the mailbox (UIDVALIDITY): another mailbox
    /// made with the same name has another one. `nil` when no sync has
    /// opened the folder yet; it is deleted only while it is empty then.
    public let uidValidity: UInt32?

    /// Create one.
    ///
    /// - Parameters:
    ///   - id: The folder.
    ///   - uidValidity: The server's number of the mailbox, if known.
    public init(id: Int64, uidValidity: UInt32?) {
        self.id = id
        self.uidValidity = uidValidity
    }
}

/// What deleting a folder or label would take with it, as the core counts
/// it from the local store (`MailService.mailboxDeleteSummary`). The app's
/// own copy of the core's `MailboxDeleteSummary`, so the views and tests
/// never depend on the bridge's type. It is also what the user approves: a
/// delete takes nothing beyond the summary it is given.
public struct FolderDeleteSummary: Equatable, Sendable {
    /// The folder, then the folders under it.
    public let folders: [FolderToDelete]
    /// The conversations in the folder and the folders under it.
    public let conversations: UInt64
    /// The folders under it, at any depth, each as its path below the folder, top to bottom.
    public let subfolders: [String]
    /// The mail rules that file mail into it.
    public let rules: UInt64

    /// Create a summary.
    ///
    /// - Parameters:
    ///   - folders: The folder and the folders under it. The core deletes
    ///     none that is missing here or is another mailbox by now; it
    ///     reports it instead.
    ///   - conversations: The conversations in the folder.
    ///   - subfolders: The names of the folders under it.
    ///   - rules: The rules that file mail into it.
    public init(folders: [FolderToDelete] = [], conversations: UInt64, subfolders: [String], rules: UInt64) {
        self.folders = folders
        self.conversations = conversations
        self.subfolders = subfolders
        self.rules = rules
    }

    /// Whether the folder can go at once, with Undo and without asking: no
    /// conversations, no subfolders and no rule that files mail into it (a
    /// folder made again would not be the one those rules name).
    public var deletesWithoutAsking: Bool {
        conversations == 0 && subfolders.isEmpty && rules == 0
    }
}

/// What came of deleting a folder (`MailService.deleteMailbox`).
public enum FolderDeletion: Equatable, Sendable {
    /// The folder and the folders under it are gone.
    case deleted
    /// Nothing was deleted: there is more in it than was approved, or another
    /// mailbox has its place. What a delete would take now, to ask again with.
    case moreThanApproved(FolderDeleteSummary)
}
