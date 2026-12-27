import Foundation

/// A sidebar row that has the folder menu (Figma "35 · Folder management").
public enum FolderMenuSubject: Hashable, Sendable {
    /// An ordinary label or folder, listed under the Labels / Folders header.
    case folder(accountID: Int64, mailboxID: Int64)
    /// One of the account's own mailboxes listed above the header (Inbox,
    /// Starred, Drafts, Sent, Archive or All Mail, Spam, Trash).
    case role(accountID: Int64, mailboxID: Int64)
    /// A parent row that is no label or folder of its own: it stands for
    /// the folders under it.
    case labelGroup(accountID: Int64, path: String)
    /// The account's "Labels" or "Folders" header.
    case folderList(accountID: Int64)
    /// The account's row.
    case account(Int64)

    /// The account the row belongs to.
    public var accountID: Int64 {
        switch self {
        case .folder(let accountID, _), .role(let accountID, _), .labelGroup(let accountID, _),
            .folderList(let accountID):
            return accountID
        case .account(let accountID):
            return accountID
        }
    }

    /// The kind of row, which decides the menu's lines.
    public var kind: FolderRowKind {
        switch self {
        case .folder:
            return .ordinary
        case .role:
            return .role
        case .labelGroup:
            return .group
        case .folderList:
            return .header
        case .account:
            return .account
        }
    }
}

/// The kinds of sidebar rows the folder menu tells apart.
public enum FolderRowKind: CaseIterable, Sendable {
    /// An ordinary label or folder.
    case ordinary
    /// One of the account's own mailboxes (cannot be renamed or deleted).
    case role
    /// A parent row that is no label or folder of its own.
    case group
    /// The "Labels" or "Folders" header.
    case header
    /// The account's row.
    case account
}

extension RowMenu {
    /// The lines about folders in a sidebar row's menu (Figma "Folder management ·
    /// states", "Right-click menus"): a label or folder has "New Label
    /// Inside…" (Gmail) or "New Folder Inside…", "Rename", "Move…" and "Delete…"; an
    /// account's own mailbox has only "New Folder Inside…", and none on
    /// Gmail; a parent that is no folder of its own has none; the Labels / Folders header and the account row have "New
    /// Label…" or "New Folder…", and the header "Sort A to Z" in a group of
    /// its own while the account has an order of its own. While the account's folders can't be changed
    /// the other lines are disabled, and the reason and what helps follow them
    /// after a separator (Figma "Folder levels").
    ///
    /// - Parameters:
    ///   - kind: The row.
    ///   - usesLabels: Whether the account has labels (Gmail).
    ///   - account: The account's name as the app shows it.
    ///   - block: Why its folders can't be changed now, if so.
    ///   - hasOwnOrder: Whether the user ordered the account's labels.
    /// - Returns: The lines; empty when the row has none of them.
    public static func folder(
        _ kind: FolderRowKind, usesLabels: Bool, account: String, block: FolderChangeBlock?, hasOwnOrder: Bool
    ) -> [RowMenuEntry] {
        let items: [RowMenuItem]
        switch kind {
        case .ordinary:
            items = [usesLabels ? .newLabelInside : .newFolderInside, .renameFolder, .moveFolder, .deleteFolder]
        case .role:
            items = usesLabels ? [] : [.newFolderInside]
        case .group:
            items = []
        case .header, .account:
            items = [usesLabels ? .newLabel : .newFolder]
        }
        // The order is kept on this Mac, so sorting works offline too.
        let sort: [RowMenuEntry] = kind == .header && hasOwnOrder ? [.separator, .item(.sortLabels, enabled: true)] : []
        guard let block, !items.isEmpty else {
            return items.map { .item($0, enabled: true) } + sort
        }
        return items.map { .item($0, enabled: false) } + sort + [
            .separator, .reason(block.reason(account: account, usesLabels: usesLabels)), .item(block.remedy, enabled: true),
        ]
    }
}
