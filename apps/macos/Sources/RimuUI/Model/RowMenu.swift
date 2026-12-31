import CoreGraphics
import Foundation
import RimuCore

/// One item of the message list's right-click menu (Figma "19 · Message
/// list menu" 337:41566).
public enum RowMenuItem: CaseIterable, Equatable, Hashable, Sendable {
    /// Reply to the row's message.
    case reply
    /// Reply to everyone on it.
    case replyAll
    /// Forward it.
    case forward
    /// Open the conversation in a new tab.
    case openInNewTab
    /// Open the conversation in a window of its own.
    case openInWindow
    /// Mark as read.
    case markRead
    /// Mark as unread.
    case markUnread
    /// Star.
    case star
    /// Unstar.
    case unstar
    /// Archive.
    case archive
    /// Move to Trash.
    case trash
    /// Delete mail in Trash for good (asking first).
    case deleteForGood
    /// Move to Spam.
    case spam
    /// Move from Spam to the Inbox.
    case notSpam
    /// Open the Snooze menu where this menu was.
    case snooze
    /// Bring a snoozed conversation back to the Inbox.
    case unsnooze
    /// Open the Move picker.
    case move
    /// Open the Label picker (Gmail).
    case label
    /// Take a waiting message out of the Outbox, back to Drafts.
    case cancelSend
    /// Print the row's message.
    case print
    /// Save the row's message as an .eml file.
    case saveMessage
    /// Show the headers of the row's message.
    case showHeaders
    /// Show the row's message as it was delivered.
    case showRawMessage
    /// Edit a saved search's name in the sidebar.
    case renameSavedSearch
    /// Remove a saved search from the sidebar.
    case removeSavedSearch
    /// Block the row's sender: their new mail goes to Spam.
    case blockSender
    /// Take the row's sender off the blocked list.
    case unblockSender
    /// Mark everything in a sidebar mailbox read.
    case markAllRead
    /// Delete everything in a sidebar Trash for good (asking first).
    case emptyTrash
    /// Name a new label inside a sidebar label (Gmail).
    case newLabelInside
    /// Name a new folder inside a sidebar folder.
    case newFolderInside
    /// Name a new label at the top of an account's labels (Gmail).
    case newLabel
    /// Name a new folder at the top of an account's folders.
    case newFolder
    /// Rename a sidebar label or folder in place.
    case renameFolder
    /// Open the picker of where a sidebar label or folder can go.
    case moveFolder
    /// Delete a sidebar label or folder (asking first when it holds anything).
    case deleteFolder
    /// Forget the user's own order of an account's labels or folders.
    case sortLabels
    /// Check an account whose server could not be reached for mail now.
    case tryAgain
    /// Sign an account in again.
    case signInAgain

    /// The item's text.
    public var title: String {
        switch self {
        case .reply: return MailCommand.reply.title
        case .replyAll: return MailCommand.replyAll.title
        case .forward: return MailCommand.forward.title
        case .openInNewTab: return MailCommand.openInNewTab.title
        case .openInWindow: return "Open in New Window"
        case .markRead: return MailCommand.markRead.title
        case .markUnread: return MailCommand.markUnread.title
        case .star: return "Star"
        case .unstar: return "Unstar"
        case .archive: return MailCommand.archive.title
        case .trash: return MailCommand.trash.title
        case .deleteForGood: return DeletionText.deleteForGood
        case .spam: return SpamAction.moveToSpam.title
        case .notSpam: return SpamAction.notSpam.title
        case .snooze: return SnoozeAction.snooze.title
        case .unsnooze: return SnoozeAction.unsnooze.title
        case .blockSender: return "Block Sender"
        case .unblockSender: return "Unblock Sender"
        case .move: return "Move…"
        case .label: return "Label…"
        case .cancelSend: return "Cancel send"
        case .print: return MailCommand.print.title
        case .saveMessage: return MailCommand.saveMessage.title
        case .showHeaders: return MailCommand.showHeaders.title
        case .showRawMessage: return MailCommand.showRawMessage.title
        case .renameSavedSearch: return "Rename"
        case .removeSavedSearch: return "Remove"
        case .markAllRead: return MailboxActionText.markAllRead
        case .emptyTrash: return DeletionText.emptyTrash
        case .newLabelInside: return "New Label Inside…"
        case .newFolderInside: return "New Folder Inside…"
        case .newLabel: return "New Label…"
        case .newFolder: return "New Folder…"
        case .renameFolder: return "Rename"
        case .moveFolder: return "Move…"
        case .deleteFolder: return "Delete…"
        case .sortLabels: return "Sort A to Z"
        case .tryAgain: return "Try Again"
        case .signInAgain: return "Sign In Again…"
        }
    }

    /// The keycap at the row's right end in a preset, for items that have a key there.
    ///
    /// - Parameter preset: The preset in use.
    /// - Returns: The key cap text, or `nil`.
    public func key(in preset: KeymapPreset) -> String? {
        switch preset {
        case .gmail:
            return key
        case .appleMail, .outlook:
            break
        }
        let label: String
        switch self {
        case .reply: label = MailCommand.reply.shortcutLabel(in: preset)
        case .replyAll: label = MailCommand.replyAll.shortcutLabel(in: preset)
        case .forward: label = MailCommand.forward.shortcutLabel(in: preset)
        case .openInNewTab: label = MailCommand.openInNewTab.shortcutLabel(in: preset)
        case .openInWindow: label = MailCommand.openInNewWindow.shortcutLabel(in: preset)
        case .markRead:
            // Apple Mail has one key that toggles; Outlook has one for each.
            let toggle: String = MailCommand.toggleRead.shortcutLabel(in: preset)
            label = toggle.isEmpty ? MailCommand.markRead.shortcutLabel(in: preset) : toggle
        case .markUnread:
            let toggle: String = MailCommand.toggleRead.shortcutLabel(in: preset)
            label = toggle.isEmpty ? MailCommand.markUnread.shortcutLabel(in: preset) : toggle
        case .star, .unstar: label = MailCommand.toggleStar.shortcutLabel(in: preset)
        case .archive: label = MailCommand.archive.shortcutLabel(in: preset)
        case .trash, .deleteForGood: label = MailCommand.trash.shortcutLabel(in: preset)
        case .spam, .notSpam: label = MailCommand.spam.shortcutLabel(in: preset)
        case .snooze, .unsnooze: label = MailCommand.snooze.shortcutLabel(in: preset)
        case .move: label = MailCommand.move.shortcutLabel(in: preset)
        case .label: label = MailCommand.label.shortcutLabel(in: preset)
        case .print, .saveMessage, .showHeaders, .showRawMessage: return key
        case .cancelSend, .renameSavedSearch, .removeSavedSearch, .blockSender, .unblockSender, .markAllRead, .emptyTrash, .newLabelInside,
            .newFolderInside, .newLabel, .newFolder, .renameFolder, .moveFolder, .deleteFolder, .sortLabels, .tryAgain, .signInAgain:
            return nil
        }
        return label.isEmpty ? nil : label
    }

    /// The keycap at the row's right end with the Gmail keys, for items that have a key.
    public var key: String? {
        switch self {
        case .reply: return "R"
        case .replyAll: return "A"
        case .forward: return "F"
        case .openInNewTab: return "⇧ O"
        case .markRead: return "⇧ I"
        case .markUnread: return "⇧ U"
        case .star, .unstar: return "S"
        case .archive: return "E"
        case .trash, .deleteForGood: return "#"
        case .spam, .notSpam: return "!"
        case .snooze, .unsnooze: return "B"
        case .move: return "V"
        case .label: return "L"
        case .print: return "⌘P"
        case .saveMessage: return "⇧⌘S"
        case .showHeaders: return "⇧⌘H"
        case .showRawMessage: return "⌥⌘U"
        case .openInWindow, .cancelSend, .renameSavedSearch, .removeSavedSearch, .blockSender, .unblockSender,
            .markAllRead, .emptyTrash, .newLabelInside, .newFolderInside, .newLabel, .newFolder, .renameFolder, .moveFolder, .deleteFolder,
            .sortLabels, .tryAgain, .signInAgain:
            return nil
        }
    }
}

/// The last line of a conversation's menu: what can be done about its sender.
public enum SenderBlockItem: Equatable, Sendable {
    /// "Block Sender": the sender is not blocked.
    case block
    /// "Unblock Sender": the sender is blocked.
    case unblock
}

/// What the delete line of a menu does.
public enum DeleteLine: Equatable, Sendable {
    /// "Move to Trash".
    case toTrash
    /// "Delete for Good…": the mail is in Trash already.
    case forGood
}

/// A line of the menu: an item, the hairline between two groups, or words.
public enum RowMenuEntry: Equatable, Sendable {
    /// An item; a disabled one is drawn at 45% and cannot be chosen.
    case item(RowMenuItem, enabled: Bool)
    /// The hairline between groups.
    case separator
    /// Why the disabled items above it can't be chosen; it cannot be chosen itself.
    case reason(String)
}

/// A list row that can be right-clicked.
public enum RowMenuSubject: Hashable, Sendable {
    /// A conversation row, or a search result.
    case conversation(UInt64)
    /// A child row of an expanded conversation.
    case child(row: UInt64, message: UInt64)
    /// An Outbox row.
    case outgoing(Int64)
    /// A saved search in the sidebar.
    case savedSearch(Int64)
    /// A label or folder row of the sidebar, its Labels / Folders header or an account row.
    case folder(FolderMenuSubject)
    /// A unified mailbox at the top of the sidebar.
    case smartMailbox(SmartMailbox)
}

/// What the open menu acts on.
public enum RowMenuTarget: Equatable, Sendable {
    /// One conversation (or search result): the clicked row.
    case conversation(UInt64)
    /// One message of an expanded conversation: reply and forward answer
    /// it, the rest acts on its conversation.
    case child(row: UInt64, message: UInt64)
    /// The selection, in list order: the click was inside it.
    case selection([UInt64])
    /// A waiting message of the Outbox.
    case outgoing(Int64)
    /// A saved search in the sidebar.
    case savedSearch(Int64)
    /// A label or folder row of the sidebar, its Labels / Folders header or an account row.
    case folder(FolderMenuSubject)
    /// A unified mailbox at the top of the sidebar.
    case smartMailbox(SmartMailbox)
}

/// The open menu.
public struct RowMenuState: Equatable, Sendable {
    /// Tells this opening from another one on the same row.
    let id: UUID = UUID()
    /// What it acts on.
    public let target: RowMenuTarget
    /// Its lines.
    public let entries: [RowMenuEntry]
    /// Where the click was, in the window's coordinates (top-left origin).
    public let point: CGPoint
    /// The highlighted line (the pointer's, or the arrow keys'), if any.
    public var highlighted: Int?
}

/// An item chosen in an open menu, taken at the click or at Return: its
/// task runs later.
public struct RowMenuPress {
    /// The item.
    let item: RowMenuItem
    /// Which opening of the menu it was chosen in.
    let menuID: UUID
    /// What the menu was for.
    let target: RowMenuTarget
    /// What Reply, Reply All or Forward answers.
    let origin: ReplyOrigin
}

/// The menu's lines, size, placement and key movement. Pure.
public enum RowMenu {
    /// The menu's width (Figma 228).
    public static let width: CGFloat = 228
    /// An item's height.
    public static let rowHeight: CGFloat = 28
    /// A separator's height: a 1 pt line with 4 above and below.
    public static let separatorHeight: CGFloat = 9
    /// The padding around the lines, border included.
    public static let padding: CGFloat = 5
    /// The least distance kept from the window's edges.
    public static let margin: CGFloat = 8

    /// The lines for one conversation: write, open, state, file, the group
    /// of Print…, Save Message…, Show Headers and Show Raw Message (Figma
    /// "37 · Save message and show original" 545:67509), and its sender
    /// (Figma "30 · Spam and blocked senders" 481:56675, 481:56771).
    ///
    /// - Parameters:
    ///   - isRead: Whether the row is read ("Mark as Unread"), else "Mark as Read".
    ///   - isStarred: Whether it is starred ("Unstar"), else "Star".
    ///   - usesLabels: Whether its account has labels (Gmail): adds "Label…".
    ///   - delete: "Move to Trash" or, in Trash, "Delete for Good…", where
    ///     the menu has no spam line (Figma "Menus in Trash" on 662:97744).
    ///   - spam: "Move to Spam" or, in a Spam folder, "Not Spam".
    ///   - spamEnabled: Whether that can be done (the account has the folder).
    ///   - sender: "Block Sender" or "Unblock Sender" as the last line;
    ///     `nil` leaves the line out (the sender is one of the user's own
    ///     addresses, or unknown).
    /// - Returns: The lines.
    public static func conversation(
        isRead: Bool, isStarred: Bool, usesLabels: Bool, delete: DeleteLine = .toTrash, spam: SpamAction = .moveToSpam, spamEnabled: Bool = true,
        snooze: SnoozeAction = .snooze, snoozeEnabled: Bool = true, sender: SenderBlockItem? = nil
    ) -> [RowMenuEntry] {
        /// An enabled line.
        func on(_ item: RowMenuItem) -> RowMenuEntry {
            .item(item, enabled: true)
        }
        var file: [RowMenuEntry] = [
            on(.archive)
        ] + deleteItems(delete, spam: .item(spamItem(spam), enabled: spamEnabled)) + [
            .item(snoozeItem(snooze), enabled: snoozeEnabled), on(.move),
        ]
        if usesLabels {
            file.append(on(.label))
        }
        var groups: [[RowMenuEntry]] = [
            [on(.reply), on(.replyAll), on(.forward)],
            [on(.openInNewTab), on(.openInWindow)],
            [on(isRead ? .markUnread : .markRead), on(isStarred ? .unstar : .star)],
            file,
            [on(.print), on(.saveMessage), on(.showHeaders), on(.showRawMessage)],
        ]
        if let sender {
            switch sender {
            case .block:
                groups.append([on(.blockSender)])
            case .unblock:
                groups.append([on(.unblockSender)])
            }
        }
        return joined(groups)
    }

    /// The delete line with the spam line after it, which mail in Trash has not.
    ///
    /// - Parameters:
    ///   - delete: What the delete line does.
    ///   - spam: The spam line.
    /// - Returns: The lines.
    private static func deleteItems(_ delete: DeleteLine, spam: RowMenuEntry) -> [RowMenuEntry] {
        switch delete {
        case .toTrash: return [.item(.trash, enabled: true), spam]
        case .forGood: return [.item(.deleteForGood, enabled: true)]
        }
    }

    /// The menu item for a spam action.
    ///
    /// - Parameter action: The action.
    /// - Returns: "Move to Spam" or "Not Spam".
    private static func spamItem(_ action: SpamAction) -> RowMenuItem {
        switch action {
        case .moveToSpam: return .spam
        case .notSpam: return .notSpam
        }
    }

    /// The menu item of a snooze action.
    ///
    /// - Parameter action: What the command does to the rows.
    /// - Returns: "Snooze" or "Unsnooze".
    private static func snoozeItem(_ action: SnoozeAction) -> RowMenuItem {
        switch action {
        case .snooze: return .snooze
        case .unsnooze: return .unsnooze
        }
    }

    /// The lines for several selected conversations: state and file, by the
    /// Bulk actions' rules (Move… and Label… need one account).
    ///
    /// - Parameters:
    ///   - state: The selection's bulk state.
    ///   - showsLabel: Whether any selected conversation's account has labels.
    ///   - delete: "Move to Trash" or, when all are in Trash, "Delete for Good…" without a spam line.
    ///   - spam: "Move to Spam" or, when all are in a Spam folder, "Not Spam".
    ///   - spamEnabled: Whether that can be done for all of them.
    /// - Returns: The lines.
    public static func selection(
        _ state: BulkActionsState, showsLabel: Bool, delete: DeleteLine = .toTrash, spam: SpamAction = .moveToSpam, spamEnabled: Bool = true,
        snooze: SnoozeAction = .snooze, snoozeEnabled: Bool = true
    ) -> [RowMenuEntry] {
        var file: [RowMenuEntry] = [
            .item(.archive, enabled: true)
        ] + deleteItems(delete, spam: .item(spamItem(spam), enabled: spamEnabled)) + [
            .item(snoozeItem(snooze), enabled: snoozeEnabled),
            .item(.move, enabled: state.moveEnabled),
        ]
        if showsLabel {
            file.append(.item(.label, enabled: state.moveEnabled))
        }
        let flags: [RowMenuEntry] = [
            .item(state.allRead ? .markUnread : .markRead, enabled: true),
            .item(state.allStarred ? .unstar : .star, enabled: true),
        ]
        return joined([flags, file])
    }

    /// The lines for a saved search in the sidebar (Figma "Saved search, menu" 414:48060).
    public static let savedSearch: [RowMenuEntry] = [
        .item(.renameSavedSearch, enabled: true), .item(.removeSavedSearch, enabled: true),
    ]

    /// The lines for a waiting Outbox message.
    public static let outgoing: [RowMenuEntry] = [.item(.cancelSend, enabled: true)]

    /// Whether an Outbox row has a menu: not while the message is going out.
    ///
    /// - Parameter phase: The message's phase.
    /// - Returns: `false` for "Sending…".
    public static func outgoingHasMenu(_ phase: OutboxPhase) -> Bool {
        switch phase {
        case .sending:
            return false
        case .queued, .scheduled, .waiting, .failed, .unsigned, .unencrypted:
            return true
        }
    }

    /// Groups with a separator between each two.
    ///
    /// - Parameter groups: The groups.
    /// - Returns: The lines.
    private static func joined(_ groups: [[RowMenuEntry]]) -> [RowMenuEntry] {
        Array(groups.joined(separator: [.separator]))
    }

    /// The menu's width at a text size's factor (`width` at 1).
    ///
    /// - Parameter scale: The text size's factor.
    /// - Returns: The width.
    public static func width(scale: CGFloat) -> CGFloat {
        TextScale.scaled(width, by: scale)
    }

    /// An item's height at a text size's factor (`rowHeight` at 1); the
    /// separators and the padding keep their size.
    ///
    /// - Parameter scale: The text size's factor.
    /// - Returns: The height.
    public static func rowHeight(scale: CGFloat) -> CGFloat {
        TextScale.scaled(rowHeight, by: scale)
    }

    /// The menu card's size.
    ///
    /// - Parameters:
    ///   - entries: Its lines.
    ///   - scale: The text size's factor (1 at Default).
    /// - Returns: The size.
    public static func size(of entries: [RowMenuEntry], scale: CGFloat = 1) -> CGSize {
        let item: CGFloat = rowHeight(scale: scale)
        let height: CGFloat = entries.reduce(2 * padding) { sum, entry in
            switch entry {
            case .item:
                return sum + item
            case .separator:
                return sum + separatorHeight
            case .reason(let text):
                return sum + RowMenuReason.height(of: text, scale: scale)
            }
        }
        return CGSize(width: width(scale: scale), height: height)
    }

    /// Where the card's top-left corner goes: at the click, opening
    /// leftwards or upwards where it would leave the window, and never
    /// closer than the margin to the window's top or left edge.
    ///
    /// - Parameters:
    ///   - click: The click, in the window's coordinates.
    ///   - size: The card's size.
    ///   - window: The window's size.
    /// - Returns: The corner.
    public static func origin(click: CGPoint, size: CGSize, in window: CGSize) -> CGPoint {
        var origin: CGPoint = click
        if origin.x + size.width > window.width - margin {
            origin.x = click.x - size.width
        }
        if origin.y + size.height > window.height - margin {
            origin.y = click.y - size.height
        }
        return CGPoint(x: max(origin.x, margin), y: max(origin.y, margin))
    }

    /// The open menu's card in the window, so a click on it is not taken
    /// for a click on the row under it.
    ///
    /// - Parameters:
    ///   - menu: The open menu.
    ///   - window: The window's size.
    ///   - scale: The text size's factor (1 at Default).
    /// - Returns: The card's frame, in the window's coordinates.
    public static func frame(of menu: RowMenuState, in window: CGSize, scale: CGFloat = 1) -> CGRect {
        let size: CGSize = size(of: menu.entries, scale: scale)
        return CGRect(origin: origin(click: menu.point, size: size, in: window), size: size)
    }

    /// Whether a line can be chosen.
    ///
    /// - Parameter entry: The line.
    /// - Returns: `true` for an enabled item.
    static func canChoose(_ entry: RowMenuEntry) -> Bool {
        switch entry {
        case .item(_, let enabled):
            return enabled
        case .separator, .reason:
            return false
        }
    }

    /// The highlighted line after an arrow key: the next line that can be
    /// chosen in that direction; from nothing, Down takes the first and Up
    /// the last; at an end it stays.
    ///
    /// - Parameters:
    ///   - current: The highlighted line, if any.
    ///   - delta: +1 for Down, -1 for Up.
    ///   - entries: The lines.
    /// - Returns: The line to highlight, or `nil` when none can be chosen.
    public static func highlight(after current: Int?, by delta: Int, in entries: [RowMenuEntry]) -> Int? {
        MenuHighlight.line(after: current, by: delta, among: entries.indices.filter { canChoose(entries[$0]) })
    }
}

/// The highlight of a menu whose lines cannot all be chosen.
enum MenuHighlight {
    /// The highlighted line after an arrow key (see `RowMenu.highlight`).
    ///
    /// - Parameters:
    ///   - current: The highlighted line, if any.
    ///   - delta: +1 for Down, -1 for Up.
    ///   - choosable: The lines that can be chosen, from the top.
    /// - Returns: The line to highlight, or `nil` when none can be chosen.
    static func line(after current: Int?, by delta: Int, among choosable: [Int]) -> Int? {
        guard let current else {
            return delta > 0 ? choosable.first : choosable.last
        }
        let next: Int? = delta > 0 ? choosable.first { $0 > current } : choosable.last { $0 < current }
        return next ?? current
    }
}
