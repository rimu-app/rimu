import Foundation
import Observation
import ShideCore

/// One account and its mailboxes in sidebar order.
public struct AccountSection: Identifiable, Equatable, Sendable {
    /// The account.
    public let account: AccountInfo
    /// Its mailboxes, ordered by `MailboxOrdering`.
    public let mailboxes: [MailboxInfo]

    /// The account id.
    public var id: Int64 { account.id }

    /// The account's inbox, if it has one.
    public var inbox: MailboxInfo? {
        mailboxes.first { $0.kind == .inbox }
    }

    /// The account's name in the sidebar and titles: its display name, else its address.
    public var name: String {
        account.displayName.isEmpty ? account.email : account.displayName
    }

    /// The special mailboxes listed first under the expanded account (Inbox,
    /// Starred, Drafts, Sent, Archive, All Mail, Spam, Trash: those it has), in order.
    public var items: [MailboxInfo] {
        mailboxes.filter { !MailboxOrdering.isOrdinaryFolder($0) }
    }

    /// The account's ordinary folders or labels, listed under `foldersHeader`.
    public var folders: [MailboxInfo] {
        mailboxes.filter(MailboxOrdering.isOrdinaryFolder)
    }

    /// The header over `folders`: "Labels" for Gmail, "Folders" otherwise.
    public var foldersHeader: String {
        account.usesLabels ? "Labels" : "Folders"
    }

    /// The icon of one of this account's mailboxes (a tag for Gmail labels).
    ///
    /// - Parameter mailbox: A mailbox of this account.
    /// - Returns: Its icon.
    public func icon(of mailbox: MailboxInfo) -> Icon {
        MailboxOrdering.icon(of: mailbox, usesLabels: account.usesLabels)
    }
}

/// What the sidebar has selected.
public enum SidebarSelection: Hashable, Sendable {
    /// A unified smart mailbox.
    case smart(SmartMailbox)
    /// One mailbox of one account (an item under an expanded account) by id.
    case mailbox(id: Int64)
}

/// The sidebar's content: smart mailboxes and accounts with their mailboxes,
/// which accounts are expanded, and the selection.
///
/// Mirrors the Figma "Sidebar": a Mailboxes group (unified across accounts),
/// then an Accounts section where each account expands to its mailboxes and
/// its folders or labels (Saved searches in Figma, not built yet).
@MainActor
@Observable
public final class SidebarModel {
    /// The smart mailboxes, in sidebar order.
    public private(set) var smart: [SmartMailboxInfo] = []
    /// Accounts with their ordered mailboxes.
    public private(set) var sections: [AccountSection] = []
    /// The selected row.
    public private(set) var selection: SidebarSelection?
    /// True once the first load finished (successfully or not).
    public private(set) var hasLoaded: Bool = false
    /// The last load error, shown in place of the sidebar.
    public private(set) var loadError: String?
    /// The accounts whose mailboxes are shown.
    public private(set) var expandedAccounts: Set<Int64>

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Called after every successful load with the smart mailboxes' counts (the dock badge).
    @ObservationIgnored var onLoaded: (@MainActor ([SmartMailboxInfo]) -> Void)?
    /// Where the expanded accounts are remembered.
    @ObservationIgnored private let expansion: AccountExpansionStore

    /// Create a model.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - expansion: Where expanded accounts are remembered (memory by default).
    public init(service: MailService, expansion: AccountExpansionStore = AccountExpansionStore(preferences: MemoryPreferences())) {
        self.service = service
        self.expansion = expansion
        self.expandedAccounts = expansion.load()
    }

    /// Whether an account's mailboxes are shown.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: `true` when expanded; accounts start collapsed.
    public func isExpanded(_ accountID: Int64) -> Bool {
        expandedAccounts.contains(accountID)
    }

    /// Forget that an account was expanded (a removed account).
    ///
    /// - Parameter accountID: The account.
    public func forgetExpansion(_ accountID: Int64) {
        guard expandedAccounts.remove(accountID) != nil else {
            return
        }
        expansion.save(expandedAccounts)
    }

    /// Expand a collapsed account or collapse an expanded one, and remember it.
    ///
    /// - Parameter accountID: The account.
    public func toggleExpanded(_ accountID: Int64) {
        if expandedAccounts.contains(accountID) {
            expandedAccounts.remove(accountID)
        } else {
            expandedAccounts.insert(accountID)
        }
        expansion.save(expandedAccounts)
    }

    /// All accounts, in order.
    public var accounts: [AccountInfo] {
        sections.map(\.account)
    }

    /// The selection on launch: All inboxes when there is any account.
    public var defaultSelection: SidebarSelection? {
        sections.isEmpty ? nil : .smart(.allInboxes)
    }

    /// The mailbox id of the selection when it is a single mailbox; `nil` for
    /// smart mailboxes and no selection.
    public var selectedMailboxID: Int64? {
        switch selection {
        case .mailbox(let id):
            return id
        case .smart, .none:
            return nil
        }
    }

    /// The list source for a selection.
    ///
    /// - Parameter selection: The sidebar row.
    /// - Returns: What the message list shows for it.
    public func source(for selection: SidebarSelection) -> ListSource {
        switch selection {
        case .smart(let kind):
            return .smart(kind)
        case .mailbox(let id):
            return .mailbox(id: id)
        }
    }

    /// The account owning a mailbox.
    ///
    /// - Parameter mailboxID: The mailbox.
    /// - Returns: The account, or `nil` when unknown.
    public func account(owning mailboxID: Int64) -> AccountInfo? {
        sections.first { $0.mailboxes.contains { $0.id == mailboxID } }?.account
    }

    /// Find a mailbox by id.
    ///
    /// - Parameter id: The mailbox id.
    /// - Returns: The mailbox, or `nil` when unknown.
    public func mailbox(id: Int64) -> MailboxInfo? {
        for section in sections {
            if let match = section.mailboxes.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    /// Mark a row as selected. The caller loads its messages.
    ///
    /// - Parameter selection: The row, or `nil` for none (search).
    public func select(_ selection: SidebarSelection?) {
        self.selection = selection
    }

    /// The title of a selection, for the toolbar: the smart mailbox's name,
    /// or "<Account> · <Folder>" for an account's mailbox ("Work · Invoices").
    ///
    /// - Parameter selection: The row.
    /// - Returns: Its title; "Mailbox" for a mailbox no account has.
    public func title(of selection: SidebarSelection) -> String {
        switch selection {
        case .smart(let kind):
            return SmartMailboxText.title(of: kind)
        case .mailbox(let id):
            guard let section = sections.first(where: { $0.mailboxes.contains { $0.id == id } }),
                let mailbox = section.mailboxes.first(where: { $0.id == id })
            else {
                return "Mailbox"
            }
            return "\(section.name) · \(MailboxOrdering.sidebarTitle(of: mailbox))"
        }
    }

    /// The unread count of a selection, for the list header and rows.
    ///
    /// - Parameter selection: The row.
    /// - Returns: Unread messages.
    public func unread(of selection: SidebarSelection) -> UInt32 {
        switch selection {
        case .smart(let kind):
            return smart.first { $0.kind == kind }?.unread ?? 0
        case .mailbox(let id):
            return mailbox(id: id)?.unread ?? 0
        }
    }

    /// Load (or reload) smart mailboxes, accounts, mailboxes and counts off the main thread.
    ///
    /// Keeps the previous content when loading fails.
    public func load() async {
        let service: MailService = self.service
        do {
            let (smart, loaded): ([SmartMailboxInfo], [AccountSection]) = try await Background.run {
                let sections: [AccountSection] = try service.accounts().map { account in
                    AccountSection(
                        account: account,
                        mailboxes: MailboxOrdering.sorted(try service.mailboxes(accountId: account.id))
                    )
                }
                return (try service.smartMailboxes(), sections)
            }
            self.smart = smart
            sections = loaded
            loadError = nil
            onLoaded?(smart)
        } catch {
            loadError = "Could not load mailboxes: \(ErrorText.describe(error))"
        }
        hasLoaded = true
    }
}

/// Labels and icons of the smart mailboxes.
public enum SmartMailboxText {
    /// The sidebar label.
    ///
    /// - Parameter kind: The smart mailbox.
    /// - Returns: Its label.
    public static func title(of kind: SmartMailbox) -> String {
        switch kind {
        case .allInboxes: return "All inboxes"
        case .starred: return "Starred"
        case .drafts: return "Drafts"
        case .sent: return "Sent"
        case .archive: return "Archive"
        case .spam: return "Spam"
        case .trash: return "Trash"
        }
    }

    /// The icon.
    ///
    /// - Parameter kind: The smart mailbox.
    /// - Returns: Its icon.
    public static func icon(of kind: SmartMailbox) -> Icon {
        switch kind {
        case .allInboxes: return .inbox
        case .starred: return .star
        case .drafts: return .draft
        case .sent: return .send
        case .archive: return .archive
        case .spam: return .spam
        case .trash: return .trash
        }
    }
}
