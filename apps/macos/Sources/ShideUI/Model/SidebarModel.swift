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
}

/// What the sidebar has selected.
public enum SidebarSelection: Hashable, Sendable {
    /// A unified smart mailbox.
    case smart(SmartMailbox)
    /// An account row: shows that account's inbox.
    case account(id: Int64)
    /// A folder (or any single mailbox) by id.
    case mailbox(id: Int64)
}

/// An ordinary folder in the sidebar's Folders section.
public struct FolderEntry: Identifiable, Equatable, Sendable {
    /// The folder.
    public let mailbox: MailboxInfo
    /// The account it belongs to.
    public let account: AccountInfo

    /// The mailbox id.
    public var id: Int64 { mailbox.id }
}

/// The sidebar's content: smart mailboxes, account rows and folders, plus the selection.
///
/// Mirrors the Figma "Sidebar": a Mailboxes group (unified across accounts),
/// an Accounts section, and here a Folders section (Saved searches in Figma,
/// not built yet).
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

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Called after every successful load with the smart mailboxes' counts (the dock badge).
    @ObservationIgnored var onLoaded: (@MainActor ([SmartMailboxInfo]) -> Void)?

    /// Create a model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// All accounts, in order.
    public var accounts: [AccountInfo] {
        sections.map(\.account)
    }

    /// The selection on launch: All inboxes when there is any account.
    public var defaultSelection: SidebarSelection? {
        sections.isEmpty ? nil : .smart(.allInboxes)
    }

    /// The ordinary folders of all accounts, by account then name; starred-like
    /// folders are left out because the smart Starred mailbox covers them.
    public var folders: [FolderEntry] {
        sections.flatMap { section in
            section.mailboxes
                .filter { $0.kind == .folder && !MailboxOrdering.isStarredLike($0) }
                .map { FolderEntry(mailbox: $0, account: section.account) }
        }
    }

    /// The mailbox id of the selection when it is a single mailbox (an account's
    /// inbox or a folder); `nil` for smart mailboxes.
    public var selectedMailboxID: Int64? {
        switch selection {
        case .mailbox(let id):
            return id
        case .account(let id):
            return sections.first { $0.id == id }?.inbox?.id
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
        case .account(let id):
            guard let inbox = sections.first(where: { $0.id == id })?.inbox else {
                return .none
            }
            return .mailbox(id: inbox.id)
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

    /// The title of a selection, for the list header.
    ///
    /// - Parameter selection: The row.
    /// - Returns: Its label.
    public func title(of selection: SidebarSelection) -> String {
        switch selection {
        case .smart(let kind):
            return SmartMailboxText.title(of: kind)
        case .account(let id):
            guard let account = sections.first(where: { $0.id == id })?.account else {
                return "Inbox"
            }
            return account.displayName.isEmpty ? account.email : account.displayName
        case .mailbox(let id):
            return mailbox(id: id).map(MailboxOrdering.displayName(of:)) ?? "Mailbox"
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
        case .account(let id):
            return sections.first { $0.id == id }?.inbox?.unread ?? 0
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
