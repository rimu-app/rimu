import Foundation
import RimuCore

/// A label or folder that is to be moved, as it was listed when the move was asked for.
public struct MovableFolder: Equatable, Sendable {
    /// Its account.
    public let accountID: Int64
    /// The mailbox.
    public let mailboxID: Int64
    /// Its path ("Clients/Acme").
    public let path: String
    /// Its own name ("Acme").
    public let name: String
    /// Whether the account has labels (Gmail).
    public let isLabel: Bool

    /// Take a folder as an account lists it.
    ///
    /// - Parameters:
    ///   - mailbox: The folder.
    ///   - section: Its account.
    init(_ mailbox: MailboxInfo, in section: AccountSection) {
        self.accountID = section.id
        self.mailboxID = mailbox.id
        self.path = MailboxOrdering.folderTitle(of: mailbox.name)
        self.name = MailboxOrdering.leafName(of: mailbox)
        self.isLabel = section.account.usesLabels
    }
}

/// A label or folder that was moved, and how Undo puts it back.
public struct MovedFolder: Equatable, Sendable {
    /// Its account.
    public let accountID: Int64
    /// The mailbox (its id stays).
    public let mailboxID: Int64
    /// Its path after the move.
    public let path: String
    /// Whether the account has labels (Gmail).
    public let isLabel: Bool
    /// Where it was.
    public let from: MoveParent
    /// Its place there when that level had an order of its own; Undo puts it
    /// back there unless the level is A to Z by then.
    public let place: LabelPlace?
    /// Whether dropping it at a place started the order of the level it is in now.
    public let startedOrder: Bool

    /// The folder it was in; `nil` for the top level and for a parent that is no folder of its own.
    var parentID: Int64? {
        switch from {
        case .mailbox(let id):
            return id
        case .topLevel, .named:
            return nil
        }
    }
}
