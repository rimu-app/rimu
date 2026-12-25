import RimuCore

/// The mail a mailbox-wide command acts on: what one sidebar row lists.
public enum MailboxScope: Hashable, Sendable {
    /// A unified mailbox.
    case smart(SmartMailbox)
    /// One mailbox of an account, or every folder under a parent row.
    case mailboxes([Int64])
}

/// The wording of the commands that act on a whole mailbox (Figma "Trash
/// and marks · states").
public enum MailboxActionText {
    /// The menu line and palette entry that mark a mailbox read.
    public static let markAllRead: String = "Mark All as Read"
}

extension RowMenu {
    /// The lines of a sidebar row's menu: those about its mail, then those
    /// about the folder, with a separator between the two groups.
    ///
    /// - Parameters:
    ///   - mailbox: The lines about its mail.
    ///   - folder: The lines about the folder.
    /// - Returns: The lines; empty when there are none of either.
    static func sidebar(mailbox: [RowMenuEntry], folder: [RowMenuEntry]) -> [RowMenuEntry] {
        mailbox.isEmpty || folder.isEmpty ? mailbox + folder : mailbox + [.separator] + folder
    }
}
