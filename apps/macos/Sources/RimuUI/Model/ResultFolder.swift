import RimuCore

/// Where a search result is, as its row says it under the time: the folder
/// and, after it, the message's labels ("Archive, Acme").
///
/// Pure: it only turns mailbox ids into the sidebar's names and icons, so a
/// renamed folder is renamed here too.
public struct ResultFolder: Equatable, Sendable {
    /// One folder or label.
    struct Name: Equatable, Sendable {
        /// The name in the row: the last part ("Acme").
        let short: String
        /// The name in the tooltip: every part ("Clients / Acme").
        let full: String
    }

    /// The icon of the first name.
    public let icon: Icon
    /// The place first, then the labels in sidebar order; never empty.
    let names: [Name]

    /// Everything in full ("Inbox, Clients, Clients / Acme"), for the tooltip and VoiceOver.
    public var title: String {
        names.map(\.full).joined(separator: ", ")
    }

    /// What the row can say, the best first: the place with the first label
    /// and the number of the others ("Inbox, Clients +2"), the same with
    /// each later label, for when that one is short enough, and the place
    /// with the number of labels ("Inbox +3"). Each once: labels under
    /// different parents can have the same last part ("Clients/Tax" and "Personal/Tax").
    public var texts: [String] {
        let labels: ArraySlice<Name> = names.dropFirst()
        guard let place = names.first?.short, !labels.isEmpty else {
            return names.map(\.short)
        }
        let others: String = labels.count > 1 ? " +\(labels.count - 1)" : ""
        var seen: Set<String> = []
        let all: [String] = labels.map { "\(place), \($0.short)\(others)" } + ["\(place) +\(labels.count)"]
        return all.filter { seen.insert($0).inserted }
    }

    /// Say where a message is.
    ///
    /// On Gmail a message is in one place, however many system mailboxes
    /// list it: Inbox, else Sent, Drafts, Trash or Spam, else Archive, else
    /// All Mail. Elsewhere every folder with a copy is named, in sidebar
    /// order, and All Mail only when no other has one. All Mail is called
    /// Archive in an account without an archive folder, as `in:archive` means it.
    ///
    /// - Parameters:
    ///   - mailboxIDs: The mailboxes that hold a copy of it.
    ///   - section: The account with its mailboxes.
    ///   - order: The user's own order of its labels.
    /// - Returns: The folder, or `nil` when none of them is in the account.
    public static func of(
        _ mailboxIDs: [Int64], in section: AccountSection, order: LabelOrder = LabelOrder()
    ) -> ResultFolder? {
        let holding: [MailboxInfo] = section.mailboxes.filter { mailboxIDs.contains($0.id) }
        let labels: [MailboxInfo] = holding.filter { isLabel($0, in: section) }
        var places: [MailboxInfo] = holding.filter { !isLabel($0, in: section) && !isSystemView($0, in: section) }
        if section.account.usesLabels {
            places = places.min { gmailRank(of: $0.kind) < gmailRank(of: $1.kind) }.map { [$0] } ?? []
        } else if holding.count > 1 {
            // It lists what the other folders hold.
            places.removeAll { $0.kind == .all }
        }
        let hasArchive: Bool = section.mailboxes.contains { $0.kind == .archive }
        let names: [(name: Name, icon: Icon)] =
            places.map { mailbox in
                let title: String = mailbox.kind == .all && !hasArchive ? "Archive" : MailboxOrdering.sidebarTitle(of: mailbox)
                return (Name(short: title, full: title), section.icon(of: mailbox))
            }
            + MovePicker.labels(labels, in: section, order: order).map { label in
                let short: String? = labels.first { $0.id == label.mailboxID }.map(MailboxOrdering.leafName(of:))
                return (Name(short: short ?? label.title, full: label.title), section.account.usesLabels ? .tag : label.icon)
            }
        return names.first.map { ResultFolder(icon: $0.icon, names: names.map(\.name)) }
    }

    /// Whether a mailbox is named after the place, as a label or an ordinary
    /// folder, by its own path. That includes one that is called Starred or
    /// Flagged: every one on Gmail, where the view of that name has Gmail's
    /// prefix, and elsewhere one inside another folder.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox.
    ///   - section: Its account.
    /// - Returns: `false` for a place and for a system view.
    private static func isLabel(_ mailbox: MailboxInfo, in section: AccountSection) -> Bool {
        if section.account.usesLabels {
            return mailbox.kind == .folder && !isSystemView(mailbox, in: section)
        }
        let isNested: Bool = MailboxOrdering.leafName(of: mailbox) != mailbox.name
        return mailbox.kind == .folder && (isNested || !MailboxOrdering.isStarredLike(mailbox))
    }

    /// Whether a mailbox is one of Gmail's views of mail that is elsewhere
    /// (Starred, Important), which is no label.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox.
    ///   - section: Its account.
    /// - Returns: `true` for a system view.
    private static func isSystemView(_ mailbox: MailboxInfo, in section: AccountSection) -> Bool {
        // Under Gmail's own prefix, whatever the language of the account.
        section.account.usesLabels && mailbox.kind == .folder && MailboxOrdering.folderTitle(of: mailbox.name) != mailbox.name
    }

    /// Which of Gmail's system mailboxes says where a message is; lower wins.
    ///
    /// - Parameter kind: The mailbox's kind.
    /// - Returns: Its rank.
    private static func gmailRank(of kind: MailboxKind) -> Int {
        switch kind {
        case .inbox:
            return 0
        case .sent:
            return 1
        case .drafts:
            return 2
        case .trash:
            return 3
        case .junk:
            return 4
        case .archive:
            return 5
        case .all:
            return 6
        case .folder:
            return 7
        }
    }
}

extension SidebarModel {
    /// The account a listed message belongs to: that of the mailbox its
    /// actions go to, or of any that holds it while a move waits for the server.
    ///
    /// - Parameter row: The message.
    /// - Returns: The account with its mailboxes, or `nil` when unknown.
    func section(of row: MessageRow) -> AccountSection? {
        guard let mailboxID = row.mailboxId ?? row.mailboxIds.first else {
            return nil
        }
        return sections.first { $0.mailboxes.contains { $0.id == mailboxID } }
    }

    /// Where a search result is.
    ///
    /// - Parameter row: The result.
    /// - Returns: Its folder and labels, or `nil` when it is in none.
    func folder(of row: MessageRow) -> ResultFolder? {
        section(of: row).flatMap { ResultFolder.of(row.mailboxIds, in: $0, order: order(of: $0.id)) }
    }
}
