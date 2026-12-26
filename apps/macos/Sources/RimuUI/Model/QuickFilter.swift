import Foundation
import RimuCore

/// A quick filter of a mailbox list (Figma "43 · Quick filters"): an icon
/// button in the toolbar that narrows the list to the conversations with a
/// matching message. Filters that are on together must all hold.
public enum QuickFilter: CaseIterable, Hashable, Sendable {
    /// Conversations with an unread message.
    case unread
    /// Conversations with a starred message.
    case starred
    /// Conversations with a message that carries a file.
    case attachments

    /// The filter's name: its button's tooltip and accessible title.
    public var title: String {
        switch self {
        case .unread: return "Unread"
        case .starred: return "Starred"
        case .attachments: return "Attachments"
        }
    }

    /// The title under the button's icon, short enough for three equal buttons.
    public var caption: String {
        switch self {
        case .unread: return "Unread"
        case .starred: return "Starred"
        case .attachments: return "Files"
        }
    }

    /// The icon of the filter's toolbar button, the same as its command's.
    public var icon: Icon {
        switch self {
        case .unread: return .mail
        case .starred: return .star
        case .attachments: return .paperclip
        }
    }

    /// The command that switches the filter on or off.
    public var command: MailCommand {
        switch self {
        case .unread: return .filterUnread
        case .starred: return .filterStarred
        case .attachments: return .filterAttachments
        }
    }

    /// The filter a command switches, if it is one of the filter commands.
    ///
    /// - Parameter command: Any command.
    /// - Returns: The filter, or `nil`.
    public static func switched(by command: MailCommand) -> QuickFilter? {
        allCases.first { $0.command == command }
    }

    /// The filters as the core takes them.
    ///
    /// - Parameter filters: The filters that are on.
    /// - Returns: The core's record.
    public static func core(_ filters: Set<QuickFilter>) -> ListFilter {
        ListFilter(
            unread: filters.contains(.unread), starred: filters.contains(.starred),
            attachments: filters.contains(.attachments))
    }

    /// The one line shown when nothing passes the filters.
    ///
    /// - Parameter filters: The filters that are on (at least one).
    /// - Returns: The line for a single filter, "No matching mail" for several.
    public static func emptyTitle(_ filters: Set<QuickFilter>) -> String {
        guard filters.count == 1, let only = filters.first else {
            return "No matching mail"
        }
        switch only {
        case .unread: return "No unread mail"
        case .starred: return "No starred mail"
        case .attachments: return "No mail with attachments"
        }
    }
}
