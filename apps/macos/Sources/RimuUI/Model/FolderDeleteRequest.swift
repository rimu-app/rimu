import Foundation

/// A folder or label the delete confirmation asks about (Figma "Label,
/// delete confirmation"), with what the delete takes with it.
public struct FolderDeleteRequest: Equatable, Sendable {
    /// The account.
    public let accountID: Int64
    /// The folder.
    public let mailboxID: Int64
    /// Its path in the sidebar's tree ("Clients/Acme").
    public let path: String
    /// Its own name ("Acme").
    public let name: String
    /// Whether the account has labels (Gmail): the wording says "label".
    public let isLabel: Bool
    /// What the delete takes with it.
    public let summary: FolderDeleteSummary
    /// How to make it again, for Undo after a delete without asking.
    public let restore: DeletedFolder

    /// The dialog's title: 'Delete the label “Receipts”?'.
    public var title: String {
        FolderDeleteText.title(name: name, isLabel: isLabel)
    }

    /// The dialog's body (see `FolderDeleteText.body`).
    public var body: String {
        FolderDeleteText.body(summary, isLabel: isLabel)
    }
}

/// A deleted empty folder, as Undo makes it again: inside its parent when
/// that is a folder of its own, at the top when it was there, else by its
/// full server name (a parent that is not a folder, such as "Alarm.com" of
/// "Alarm.com/[Notion]").
public struct DeletedFolder: Equatable, Sendable {
    /// The account.
    public let accountID: Int64
    /// The parent folder, when it is a folder of its own.
    public let parentID: Int64?
    /// Whether it was at the top of the account's folders.
    public let isTopLevel: Bool
    /// Its full name on the server ("Clients/Acme").
    public let serverName: String
    /// Its path in the sidebar's tree.
    public let path: String
    /// Its own name.
    public let name: String
    /// Whether the account has labels (Gmail).
    public let isLabel: Bool
}
