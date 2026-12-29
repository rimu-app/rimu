import Foundation

/// One item of a message's "More" menu (Figma "Copy as Markdown"). Each is
/// a command, carried out on the message the menu belongs to.
public enum MessageMenuItem: CaseIterable, Equatable, Hashable, Sendable {
    /// Copy the message as Markdown.
    case copyMessage
    /// Copy the whole conversation as Markdown.
    case copyConversation
    /// Print the message.
    case print
    /// Save the message as an .eml file.
    case saveMessage
    /// Show the message's headers.
    case showHeaders
    /// Show the message as it was delivered.
    case showRawMessage

    /// The command that gives the item its title and key.
    public var command: MailCommand {
        switch self {
        case .copyMessage: return .copyMessageMarkdown
        case .copyConversation: return .copyConversationMarkdown
        case .print: return .print
        case .saveMessage: return .saveMessage
        case .showHeaders: return .showHeaders
        case .showRawMessage: return .showRawMessage
        }
    }
}

/// A line of the "More" menu.
public enum MessageMenuEntry: Equatable, Sendable {
    /// An item.
    case item(MessageMenuItem)
    /// The hairline between two groups.
    case separator
}

/// An open "More" menu.
public struct MessageMenuState: Equatable, Sendable {
    /// The message it belongs to.
    public let messageID: UInt64
    /// Its lines.
    public let entries: [MessageMenuEntry]
    /// The highlighted line.
    public var highlighted: Int = 0

    /// The item highlighted now, if any.
    public var highlightedItem: MessageMenuItem? {
        guard entries.indices.contains(highlighted) else {
            return nil
        }
        switch entries[highlighted] {
        case .item(let item):
            return item
        case .separator:
            return nil
        }
    }
}

/// The lines of the "More" menu and how the highlight moves over them.
public enum MessageMenu {
    /// The menu's width at the Default text size.
    public static let width: CGFloat = 292

    /// The menu's lines.
    ///
    /// - Parameter messageCount: The messages of the conversation; the line
    ///   that copies all of them is there from two up.
    /// - Returns: The lines, from the top.
    public static func entries(messageCount: Int) -> [MessageMenuEntry] {
        let copies: [MessageMenuItem] = messageCount > 1 ? [.copyMessage, .copyConversation] : [.copyMessage]
        let others: [MessageMenuItem] = [.print, .saveMessage, .showHeaders, .showRawMessage]
        return copies.map(MessageMenuEntry.item) + [.separator] + others.map(MessageMenuEntry.item)
    }

    /// The highlighted line after an arrow key: the next item in that
    /// direction; at an end it stays.
    ///
    /// - Parameters:
    ///   - current: The highlighted line.
    ///   - delta: +1 for Down, -1 for Up.
    ///   - entries: The lines.
    /// - Returns: The line to highlight.
    public static func highlight(after current: Int, by delta: Int, in entries: [MessageMenuEntry]) -> Int {
        MenuHighlight.line(after: current, by: delta, among: entries.indices.filter { entries[$0] != .separator }) ?? current
    }
}
