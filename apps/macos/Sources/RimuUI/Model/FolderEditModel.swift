import Foundation
import Observation

/// Where a new folder is being named: inside which row.
public enum FolderParent: Equatable, Sendable {
    /// Inside an ordinary label or folder.
    case folder(mailboxID: Int64, path: String)
    /// Inside one of the account's own mailboxes (Inbox, Sent, …; not on Gmail).
    case role(mailboxID: Int64)

    /// The parent's mailbox.
    public var mailboxID: Int64 {
        switch self {
        case .folder(let mailboxID, _), .role(let mailboxID):
            return mailboxID
        }
    }
}

/// What the sidebar's folder name field is editing.
public enum FolderEdit: Equatable, Sendable {
    /// A folder about to be created: its row shows under the parent (at the
    /// end of the account's list for the top level) and nothing exists on
    /// the server until the name is confirmed.
    case new(accountID: Int64, parent: FolderParent?, isLabel: Bool)
    /// A folder's own name, in place on its row.
    case rename(accountID: Int64, mailboxID: Int64, path: String, name: String, isLabel: Bool)

    /// The account.
    public var accountID: Int64 {
        switch self {
        case .new(let accountID, _, _), .rename(let accountID, _, _, _, _):
            return accountID
        }
    }

    /// Whether the account has labels (Gmail).
    public var isLabel: Bool {
        switch self {
        case .new(_, _, let isLabel), .rename(_, _, _, _, let isLabel):
            return isLabel
        }
    }
}

/// What to do with a confirmed name.
public enum FolderEditCommit: Equatable, Sendable {
    /// Create a folder with this own name inside the parent (or at the top).
    case create(accountID: Int64, parent: FolderParent?, name: String, isLabel: Bool)
    /// Give a folder another own name.
    case rename(accountID: Int64, mailboxID: Int64, path: String, from: String, to: String, isLabel: Bool)
}

/// The sidebar's name field for folders and labels (Figma "Label, renaming
/// in place" and "Naming in the sidebar"): what it edits, the text typed and
/// a token that hands it the keyboard. Return or the field losing the
/// keyboard confirms, Esc gives up; an empty name, or a rename to the same
/// name, does nothing.
@MainActor
@Observable
public final class FolderEditModel {
    /// What the field edits, while it is open.
    public private(set) var edit: FolderEdit?
    /// The field's text.
    public var text: String = ""
    /// Goes up each time the field opens, so the view gives it the keyboard.
    public private(set) var token: Int = 0

    /// Create a closed field.
    public init() {}

    /// Open the field for a new folder: "New Label" or "New Folder", all selected.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - parent: The row it goes inside, or `nil` for the top level.
    ///   - isLabel: Whether the account has labels (Gmail).
    public func beginNew(accountID: Int64, parent: FolderParent?, isLabel: Bool) {
        edit = .new(accountID: accountID, parent: parent, isLabel: isLabel)
        text = FolderDeleteText.newName(isLabel: isLabel)
        token += 1
    }

    /// Open the field on a folder's row, holding its own name, all selected.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - mailboxID: The folder.
    ///   - path: Its path in the tree.
    ///   - name: Its own name.
    ///   - isLabel: Whether the account has labels (Gmail).
    public func beginRename(accountID: Int64, mailboxID: Int64, path: String, name: String, isLabel: Bool) {
        edit = .rename(accountID: accountID, mailboxID: mailboxID, path: path, name: name, isLabel: isLabel)
        text = name
        token += 1
    }

    /// The folder being renamed, if any.
    public var renamedID: Int64? {
        switch edit {
        case .rename(_, let mailboxID, _, _, _):
            return mailboxID
        case .new, nil:
            return nil
        }
    }

    /// The new row being named, if any: its account and parent.
    public var newRow: (accountID: Int64, parent: FolderParent?)? {
        switch edit {
        case .new(let accountID, let parent, _):
            return (accountID, parent)
        case .rename, nil:
            return nil
        }
    }

    /// Close the field without doing anything.
    public func cancel() {
        edit = nil
        text = ""
    }

    /// Close the field and say what the name asks for.
    ///
    /// - Returns: The create or rename to run; `nil` for a closed field, an
    ///   empty name (spaces only), or a rename to the name it already has.
    public func finish() -> FolderEditCommit? {
        guard let edit else {
            return nil
        }
        let name: String = text.trimmingCharacters(in: .whitespacesAndNewlines)
        cancel()
        guard !name.isEmpty else {
            return nil
        }
        switch edit {
        case .new(let accountID, let parent, let isLabel):
            return .create(accountID: accountID, parent: parent, name: name, isLabel: isLabel)
        case .rename(let accountID, let mailboxID, let path, let old, let isLabel):
            guard name != old else {
                return nil
            }
            return .rename(accountID: accountID, mailboxID: mailboxID, path: path, from: old, to: name, isLabel: isLabel)
        }
    }
}
