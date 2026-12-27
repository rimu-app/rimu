import Foundation
import RimuCore

/// An action on several selected rows at once.
public enum BulkAction: Equatable, Sendable {
    /// Archive (`e`).
    case archive
    /// Move to Trash (`#`).
    case trash
    /// Move to Spam (`!`).
    case spam
    /// Move from Spam to the Inbox (`!` in a Spam folder).
    case notSpam
    /// Move to a folder or label (`v`).
    case move(folder: String)
    /// Add a Gmail label, keeping the conversations where they are (`l`).
    case addLabel(name: String)
    /// Take a Gmail label off (`l` on a label every conversation has).
    /// `leavesList` is set when the list shows that label, so the
    /// conversations leave it.
    case removeLabel(name: String, leavesList: Bool)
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
    /// - Parameters:
    ///   - count: Rows it acted on.
    ///   - scope: What each stood for ("Archived 3 messages" for search results).
    /// - Returns: The text.
    func label(count: Int, of scope: RowScope = .conversation) -> String {
        let plural: Bool = count != 1
        switch self {
        case .archive:
            return plural ? "Archived \(scope.counted(count))" : "Archived"
        case .trash:
            return plural ? "Moved \(scope.counted(count)) to Trash" : "Moved to Trash"
        case .spam:
            return plural ? "Moved \(scope.counted(count)) to Spam" : SpamAction.moveToSpam.doneLabel
        case .notSpam:
            return plural ? "Moved \(scope.counted(count)) to Inbox" : SpamAction.notSpam.doneLabel
        case .move(let folder):
            return plural ? "Moved \(scope.counted(count)) to \(folder)" : "Moved to \(folder)"
        case .addLabel(let name):
            return plural ? "Added \(name) to \(scope.counted(count))" : "Added \(name)"
        case .removeLabel(let name, _):
            return plural ? "Removed \(name) from \(scope.counted(count))" : "Removed \(name)"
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
        case .spam:
            return SpamAction.moveToSpam.title
        case .notSpam:
            return SpamAction.notSpam.title
        case .move:
            return MailCommand.move.title
        case .addLabel, .removeLabel:
            return MailCommand.label.title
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
        case .archive, .trash, .spam, .notSpam, .move:
            return true
        case .removeLabel(_, let leavesList):
            return leavesList
        case .markRead, .markUnread, .star, .unstar, .addLabel:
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

    /// The Mark button's key cap in a preset: Gmail's "⇧ I" or "⇧ U", Apple
    /// Mail's one toggle key, Outlook's key for read or for unread.
    ///
    /// - Parameter preset: The preset in use.
    /// - Returns: The key cap text.
    public func markKey(in preset: KeymapPreset) -> String {
        switch preset {
        case .gmail:
            return markKey
        case .appleMail, .outlook:
            let toggle: String = MailCommand.toggleRead.shortcutLabel(in: preset)
            return toggle.isEmpty ? (allRead ? MailCommand.markUnread : MailCommand.markRead).shortcutLabel(in: preset) : toggle
        }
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

/// A row of the Move and Label pickers: a mailbox, or an account's top level (for a folder that is moved).
public struct MoveDestination: Equatable, Identifiable, Sendable {
    /// The mailbox; `nil` for the top level, which shows the account's icon.
    public let mailboxID: Int64?
    /// Its name in the picker ("Inbox", "Clients / Acme").
    public let title: String
    /// Its icon.
    public let icon: Icon

    /// Identifies the row by its mailbox.
    public var id: Int64? {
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

    /// "Label N conversation(s)…".
    ///
    /// - Parameter count: The conversations.
    /// - Returns: The prompt.
    public static func labelPrompt(count: Int) -> String {
        count == 1 ? "Label 1 conversation…" : "Label \(count) conversations…"
    }

    /// An account's labels in tree order ("Parent / Child"), for the Label
    /// picker: every one is offered, the current one too (it can be taken off).
    ///
    /// - Parameters:
    ///   - section: The account with its mailboxes.
    ///   - order: The user's own order of its labels.
    /// - Returns: The labels, in order.
    public static func labels(in section: AccountSection, order: LabelOrder) -> [MoveDestination] {
        labels(section.folders, in: section, order: order)
    }

    /// Some of an account's labels, in the order and with the titles of `labels(in:order:)`.
    ///
    /// - Parameters:
    ///   - folders: The labels.
    ///   - section: Their account.
    ///   - order: The user's own order of its labels.
    /// - Returns: The labels, in order.
    static func labels(_ folders: [MailboxInfo], in section: AccountSection, order: LabelOrder) -> [MoveDestination] {
        let delimiter: Character = LabelTree.delimiter(of: section.folders)
        return folderRows(LabelTree.build(folders, delimiter: delimiter, order: order), parents: []).map { mailbox, title in
            MoveDestination(mailboxID: mailbox.id, title: title, icon: section.icon(of: mailbox))
        }
    }

    /// Where a folder can be moved: "Top level of Work" unless it is there,
    /// then Inbox outside Gmail, where folders can be inside it, and the
    /// account's folders in tree order ("Parent / Child"), without the folder
    /// itself, what is inside it and its parent. A parent that is no folder
    /// of its own is not offered.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - section: Its account.
    ///   - order: The user's own order of its labels.
    /// - Returns: The places, in order.
    static func parents(for folder: MovableFolder, in section: AccountSection, order: LabelOrder) -> [MoveDestination] {
        // An account can have hierarchies with different delimiters.
        let delimiter: Character =
            section.folders.first { $0.id == folder.mailboxID }?.hierarchyDelimiter ?? LabelTree.delimiter(of: section.folders)
        let parent: String? = SidebarFolderPaths.parent(of: folder.path, delimiter: delimiter)
        let top: [MoveDestination] =
            parent == nil
            ? [] : [MoveDestination(mailboxID: nil, title: FolderDeleteText.topLevel(of: section.name), icon: .folder)]
        let excluded: Set<Int64> = Set(
            section.mailboxes.filter { mailbox in
                let path: String = MailboxOrdering.folderTitle(of: mailbox.name)
                return path == parent || SidebarFolderPaths.isSelfOrDescendant(path, of: folder.path, delimiter: delimiter)
            }.map(\.id))
        let inbox: [MoveDestination] =
            section.account.usesLabels
            ? []
            : section.mailboxes.filter { $0.kind == .inbox }.map { mailbox in
                MoveDestination(mailboxID: mailbox.id, title: MailboxOrdering.displayName(of: mailbox), icon: section.icon(of: mailbox))
            }
        return top + (inbox + labels(in: section, order: order)).filter { $0.mailboxID.map(excluded.contains) == false }
    }

    /// "Move “Acme” into…".
    ///
    /// - Parameter folder: The folder's own name.
    /// - Returns: The prompt.
    static func folderPrompt(_ folder: String) -> String {
        "Move “\(folder)” into…"
    }

    /// The name the picker offers to create: the typed text when nothing
    /// matches it (Figma "Label picker, new label" 332:40815).
    ///
    /// - Parameters:
    ///   - query: The typed text.
    ///   - matches: How many destinations match it.
    /// - Returns: The trimmed name, or `nil` when something matches or nothing is typed.
    public static func nameToCreate(query: String, matches: Int) -> String? {
        let name: String = query.trimmingCharacters(in: .whitespaces)
        return matches == 0 && !name.isEmpty ? name : nil
    }

    /// An account's destinations: Inbox, its archive (Archive or All Mail),
    /// its labels or folders in tree order ("Parent / Child"), Spam and
    /// Trash; not Drafts, Sent, Starred, and not the mailboxes excluded (the
    /// current one).
    ///
    /// - Parameters:
    ///   - section: The account with its mailboxes.
    ///   - order: The user's own order of its labels.
    ///   - excluding: Mailboxes not offered.
    /// - Returns: The destinations, in order.
    public static func destinations(
        in section: AccountSection, order: LabelOrder, excluding: Set<Int64>
    ) -> [MoveDestination] {
        /// A destination for a mailbox.
        func destination(_ mailbox: MailboxInfo, title: String? = nil) -> MoveDestination {
            MoveDestination(
                mailboxID: mailbox.id, title: title ?? MailboxOrdering.sidebarTitle(of: mailbox), icon: section.icon(of: mailbox))
        }
        let byKind: (MailboxKind) -> [MoveDestination] = { kind in
            section.mailboxes.filter { $0.kind == kind }.map { destination($0) }
        }
        var result: [MoveDestination] = byKind(.inbox) + byKind(.archive) + byKind(.all)
        result += folderRows(LabelTree.build(section.folders, order: order), parents: []).map { node, title in destination(node, title: title) }
        result += byKind(.junk) + byKind(.trash)
        return result.filter { $0.mailboxID.map(excluding.contains) == false }
    }

    /// The labels or folders in tree order with their "Parent / Child"
    /// titles. The tree is built with one delimiter; a folder whose server
    /// name has another is titled by its own (`MailboxOrdering.pathTitle`).
    ///
    /// - Parameters:
    ///   - nodes: The nodes.
    ///   - parents: The titles above them.
    /// - Returns: Each real mailbox with its title.
    private static func folderRows(_ nodes: [LabelNode], parents: [String]) -> [(MailboxInfo, String)] {
        nodes.flatMap { node -> [(MailboxInfo, String)] in
            let path: [String] = parents + [node.title]
            let own: [(MailboxInfo, String)] = node.mailbox.map { mailbox in
                [(mailbox, mailbox.delimiter == nil ? path.joined(separator: " / ") : MailboxOrdering.pathTitle(of: mailbox))]
            } ?? []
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
