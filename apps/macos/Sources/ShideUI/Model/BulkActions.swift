import Foundation
import ShideCore

/// An action on several selected conversations at once.
public enum BulkAction: Equatable, Sendable {
    /// Archive (`e`).
    case archive
    /// Move to Trash (`#`).
    case trash
    /// Move to a folder or label (`v`).
    case move(folder: String)
    /// Mark read (`⇧I`).
    case markRead
    /// Mark unread (`⇧U`).
    case markUnread
    /// Star (`s`).
    case star
    /// Unstar (`s` when all are starred).
    case unstar

    /// The undo bar's (and Activity's) wording: "Archived 3 conversations",
    /// "Marked 3 as read"; for one conversation the single-action wording.
    ///
    /// - Parameter count: Conversations it acted on.
    /// - Returns: The text.
    public func label(count: Int) -> String {
        let plural: Bool = count != 1
        switch self {
        case .archive:
            return plural ? "Archived \(count) conversations" : "Archived"
        case .trash:
            return plural ? "Moved \(count) conversations to Trash" : "Moved to Trash"
        case .move(let folder):
            return plural ? "Moved \(count) conversations to \(folder)" : "Moved to \(folder)"
        case .markRead:
            return plural ? "Marked \(count) as read" : "Marked read"
        case .markUnread:
            return plural ? "Marked \(count) as unread" : "Marked unread"
        case .star:
            return plural ? "Starred \(count)" : "Starred"
        case .unstar:
            return plural ? "Unstarred \(count)" : "Unstarred"
        }
    }

    /// The command it stands for, for the "<Command> failed: …" notice.
    public var commandTitle: String {
        switch self {
        case .archive:
            return MailCommand.archive.title
        case .trash:
            return MailCommand.trash.title
        case .move:
            return MailCommand.move.title
        case .markRead:
            return MailCommand.markRead.title
        case .markUnread:
            return MailCommand.markUnread.title
        case .star:
            return "Star"
        case .unstar:
            return "Unstar"
        }
    }

    /// Whether the conversations leave the list.
    public var removesRows: Bool {
        switch self {
        case .archive, .trash, .move:
            return true
        case .markRead, .markUnread, .star, .unstar:
            return false
        }
    }
}

/// The "Bulk actions" buttons for a selection (Figma 153:322): "Mark read"
/// becomes "Mark unread" (⇧ U) when every conversation is read, "Star"
/// becomes "Unstar" when all are starred, and Move is disabled across accounts.
public struct BulkActionsState: Equatable, Sendable {
    /// Whether every selected conversation is read.
    public let allRead: Bool
    /// Whether every selected conversation is starred.
    public let allStarred: Bool
    /// Whether the selection is within one account (Move works).
    public let moveEnabled: Bool

    /// The state for selected rows.
    ///
    /// - Parameters:
    ///   - rows: The selected rows.
    ///   - accountCount: How many accounts they belong to.
    public init(rows: [MessageRow], accountCount: Int) {
        allRead = !rows.isEmpty && rows.allSatisfy(\.isRead)
        allStarred = !rows.isEmpty && rows.allSatisfy(\.isStarred)
        moveEnabled = accountCount <= 1
    }

    /// "Mark read" or "Mark unread".
    public var markTitle: String {
        allRead ? "Mark unread" : "Mark read"
    }

    /// "⇧ I" or "⇧ U".
    public var markKey: String {
        allRead ? "⇧ U" : "⇧ I"
    }

    /// "Star" or "Unstar".
    public var starTitle: String {
        allStarred ? "Unstar" : "Star"
    }

    /// "N conversations selected".
    ///
    /// - Parameter count: The selected conversations.
    /// - Returns: The title.
    public static func title(count: Int) -> String {
        "\(count) conversations selected"
    }
}

/// A mailbox conversations can be moved to.
public struct MoveDestination: Equatable, Identifiable, Sendable {
    /// The mailbox.
    public let mailboxID: Int64
    /// Its name in the picker ("Inbox", "Clients / Acme").
    public let title: String
    /// Its icon.
    public let icon: Icon

    /// Identifies the row by its mailbox.
    public var id: Int64 {
        mailboxID
    }
}

/// The Move picker's destinations and filtering (Figma "Several selected,
/// move" 154:16495).
public enum MovePicker {
    /// "Move N conversation(s) to…".
    ///
    /// - Parameter count: The conversations.
    /// - Returns: The prompt.
    public static func prompt(count: Int) -> String {
        count == 1 ? "Move 1 conversation to…" : "Move \(count) conversations to…"
    }

    /// An account's destinations: Inbox, its archive (Archive or All Mail),
    /// its labels or folders in tree order ("Parent / Child"), Spam and
    /// Trash; not Drafts, Sent, Starred, and not the mailboxes excluded (the
    /// current one).
    ///
    /// - Parameters:
    ///   - section: The account with its mailboxes.
    ///   - excluding: Mailboxes not offered.
    /// - Returns: The destinations, in order.
    public static func destinations(in section: AccountSection, excluding: Set<Int64>) -> [MoveDestination] {
        /// A destination for a mailbox.
        func destination(_ mailbox: MailboxInfo, title: String? = nil) -> MoveDestination {
            MoveDestination(
                mailboxID: mailbox.id, title: title ?? MailboxOrdering.sidebarTitle(of: mailbox), icon: section.icon(of: mailbox))
        }
        let byKind: (MailboxKind) -> [MoveDestination] = { kind in
            section.mailboxes.filter { $0.kind == kind }.map { destination($0) }
        }
        var result: [MoveDestination] = byKind(.inbox) + byKind(.archive) + byKind(.all)
        result += folderRows(LabelTree.build(section.folders), parents: []).map { node, title in destination(node, title: title) }
        result += byKind(.junk) + byKind(.trash)
        return result.filter { !excluding.contains($0.mailboxID) }
    }

    /// The labels or folders in tree order with their "Parent / Child" titles.
    ///
    /// - Parameters:
    ///   - nodes: The nodes.
    ///   - parents: The titles above them.
    /// - Returns: Each real mailbox with its title.
    private static func folderRows(_ nodes: [LabelNode], parents: [String]) -> [(MailboxInfo, String)] {
        nodes.flatMap { node -> [(MailboxInfo, String)] in
            let path: [String] = parents + [node.title]
            let own: [(MailboxInfo, String)] = node.mailbox.map { [($0, path.joined(separator: " / "))] } ?? []
            return own + folderRows(node.children, parents: path)
        }
    }

    /// Filter destinations by a typed query, fuzzy like the command palette.
    ///
    /// - Parameters:
    ///   - destinations: The destinations, in order.
    ///   - query: The typed text.
    /// - Returns: The matches, best first (all, in order, for an empty query).
    public static func filter(_ destinations: [MoveDestination], query: String) -> [MoveDestination] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            return destinations
        }
        return destinations.enumerated()
            .compactMap { index, destination in PaletteMatcher.score(query, in: destination.title).map { (destination, $0, index) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
            .map(\.0)
    }
}
