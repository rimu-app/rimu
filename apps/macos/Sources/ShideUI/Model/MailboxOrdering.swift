import ShideCore

/// Sidebar order, display names and symbols for mailboxes.
///
/// Order: Inbox, starred-like folders, ordinary folders, Sent, Drafts,
/// Archive, All Mail, Junk, Trash. Ties are broken by display name.
public enum MailboxOrdering {
    /// Folder leaf names (lowercased) that act as a "Starred" view.
    static let starredNames: Set<String> = ["starred", "flagged"]

    /// Sort mailboxes into sidebar order.
    ///
    /// - Parameter mailboxes: Mailboxes of one account, in any order.
    /// - Returns: The same mailboxes in sidebar order.
    public static func sorted(_ mailboxes: [MailboxInfo]) -> [MailboxInfo] {
        mailboxes.sorted { lhs, rhs in
            let (left, right): (Int, Int) = (rank(of: lhs), rank(of: rhs))
            if left != right {
                return left < right
            }
            return displayName(of: lhs).localizedStandardCompare(displayName(of: rhs)) == .orderedAscending
        }
    }

    /// The position group of a mailbox in the sidebar; lower comes first.
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: Its rank.
    public static func rank(of mailbox: MailboxInfo) -> Int {
        switch mailbox.kind {
        case .inbox:
            return 0
        case .folder:
            return isStarredLike(mailbox) ? 1 : 2
        case .sent:
            return 3
        case .drafts:
            return 4
        case .archive:
            return 5
        case .all:
            return 6
        case .junk:
            return 7
        case .trash:
            return 8
        }
    }

    /// Whether an ordinary folder is a "Starred" view such as Gmail's `[Gmail]/Starred`.
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: `true` for a folder whose leaf name is Starred or Flagged.
    public static func isStarredLike(_ mailbox: MailboxInfo) -> Bool {
        mailbox.kind == .folder && starredNames.contains(leafName(of: mailbox.name).lowercased())
    }

    /// The name shown in the sidebar: "Inbox" for the inbox, otherwise the last
    /// path component of the server name (`[Gmail]/Sent Mail` becomes "Sent Mail").
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: The display name.
    public static func displayName(of mailbox: MailboxInfo) -> String {
        mailbox.kind == .inbox ? "Inbox" : leafName(of: mailbox.name)
    }

    /// The SF Symbol for a mailbox.
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: A system image name.
    public static func symbolName(of mailbox: MailboxInfo) -> String {
        switch mailbox.kind {
        case .inbox:
            return "tray"
        case .folder:
            return isStarredLike(mailbox) ? "star" : "folder"
        case .sent:
            return "paperplane"
        case .drafts:
            return "doc"
        case .archive:
            return "archivebox"
        case .all:
            return "tray.full"
        case .junk:
            return "xmark.bin"
        case .trash:
            return "trash"
        }
    }

    /// The last `/`-separated component of a server-side mailbox name.
    ///
    /// - Parameter name: The full name.
    /// - Returns: The leaf, or the whole name when it has no separator.
    static func leafName(of name: String) -> String {
        let leaf: Substring = name.split(separator: "/").last ?? Substring(name)
        return leaf.isEmpty ? name : String(leaf)
    }
}
