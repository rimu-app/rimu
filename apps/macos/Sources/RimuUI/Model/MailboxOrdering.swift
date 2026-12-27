import RimuCore

/// Sidebar order, display names and symbols for mailboxes.
///
/// Order (Figma sidebar, per account): Inbox, starred-like folders, Drafts,
/// Sent, Archive, All Mail, Junk, Trash, then the ordinary folders. Ties are
/// broken by display name.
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
            return isStarredLike(mailbox) ? 1 : folderRank
        case .drafts:
            return 2
        case .sent:
            return 3
        case .archive:
            return 4
        case .all:
            return 5
        case .junk:
            return 6
        case .trash:
            return 7
        }
    }

    /// The rank of ordinary folders and labels: after every special mailbox.
    static let folderRank: Int = 8

    /// Whether a mailbox is an ordinary folder or label, listed under the
    /// account's "Folders" or "Labels" header rather than as a special item.
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: `true` for folders that are not starred-like.
    public static func isOrdinaryFolder(_ mailbox: MailboxInfo) -> Bool {
        rank(of: mailbox) == folderRank
    }

    /// The name of a mailbox as an item under its account in the sidebar (and
    /// in the toolbar title): fixed names for the special mailboxes (Inbox,
    /// Starred, Drafts, Sent, Archive, All Mail, Spam, Trash), the exact server
    /// name for folders and labels.
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: The item title.
    public static func sidebarTitle(of mailbox: MailboxInfo) -> String {
        switch mailbox.kind {
        case .inbox:
            return "Inbox"
        case .folder:
            return isStarredLike(mailbox) ? "Starred" : folderTitle(of: mailbox.name)
        case .drafts:
            return "Drafts"
        case .sent:
            return "Sent"
        case .archive:
            return "Archive"
        case .all:
            return "All Mail"
        case .junk:
            return "Spam"
        case .trash:
            return "Trash"
        }
    }

    /// Whether an ordinary folder is a "Starred" view such as Gmail's `[Gmail]/Starred`.
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: `true` for a folder whose leaf name is Starred or Flagged.
    public static func isStarredLike(_ mailbox: MailboxInfo) -> Bool {
        mailbox.kind == .folder && starredNames.contains(leafName(of: mailbox).lowercased())
    }

    /// A folder's or label's title: its server name, without Gmail's
    /// `[Gmail]/` system prefix, which is not part of the label's name.
    ///
    /// - Parameter name: The full server-side name.
    /// - Returns: The title, e.g. "Clients/Acme" or "Important".
    public static func folderTitle(of name: String) -> String {
        for prefix: String in ["[Gmail]/", "[Google Mail]/"] where name.hasPrefix(prefix) {
            return String(name.dropFirst(prefix.count))
        }
        return name
    }

    /// The name shown in the sidebar: "Inbox" for the inbox, otherwise the last
    /// path component of the server name (`[Gmail]/Sent Mail` becomes "Sent Mail").
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: The display name.
    public static func displayName(of mailbox: MailboxInfo) -> String {
        mailbox.kind == .inbox ? "Inbox" : leafName(of: mailbox)
    }

    /// The icon for a mailbox.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox.
    ///   - usesLabels: Whether the account's folders are Gmail labels (tag
    ///     icon) rather than folders (folder icon).
    /// - Returns: An icon from the Figma set.
    public static func icon(of mailbox: MailboxInfo, usesLabels: Bool = false) -> Icon {
        switch mailbox.kind {
        case .inbox:
            return .inbox
        case .folder:
            if isStarredLike(mailbox) {
                return .star
            }
            return usesLabels ? .tag : .folder
        case .sent:
            return .send
        case .drafts:
            return .draft
        case .archive, .all:
            return .archive
        case .junk:
            return .spam
        case .trash:
            return .trash
        }
    }

    /// The last component of a server-side mailbox name, split on a delimiter.
    ///
    /// - Parameters:
    ///   - name: The full name.
    ///   - delimiter: The server's hierarchy delimiter ("/" unless given).
    /// - Returns: The leaf, or the whole name when it has no separator.
    static func leafName(of name: String, delimiter: Character = "/") -> String {
        let leaf: Substring = name.split(separator: delimiter).last ?? Substring(name)
        return leaf.isEmpty ? name : String(leaf)
    }

    /// Every part of a folder's or label's name, split on its server's
    /// delimiter ("Clients / Acme" for "Clients/Acme"), without Gmail's prefix.
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: The title.
    static func pathTitle(of mailbox: MailboxInfo) -> String {
        folderTitle(of: mailbox.name).split(separator: mailbox.hierarchyDelimiter).joined(separator: " / ")
    }

    /// The last component of a mailbox's name, split on its server's delimiter
    /// ("Acme" for "Clients/Acme", or for "Clients.Acme" on a "." server).
    ///
    /// - Parameter mailbox: The mailbox.
    /// - Returns: Its own name.
    public static func leafName(of mailbox: MailboxInfo) -> String {
        leafName(of: mailbox.name, delimiter: mailbox.hierarchyDelimiter)
    }
}

extension MailboxInfo {
    /// The server's hierarchy delimiter for this mailbox's name, as the
    /// core read it from the folder listing; "/" when it is not known yet or
    /// the server has no hierarchy.
    public var hierarchyDelimiter: Character {
        delimiter.flatMap(\.first) ?? "/"
    }
}
