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
}

/// Accounts and mailboxes for the sidebar, with the selected mailbox.
@MainActor
@Observable
public final class SidebarModel {
    /// Accounts with their ordered mailboxes.
    public private(set) var sections: [AccountSection] = []
    /// The mailbox whose messages the list shows.
    public private(set) var selectedMailboxID: Int64?
    /// True once the first load finished (successfully or not).
    public private(set) var hasLoaded: Bool = false
    /// The last load error, shown in place of the sidebar.
    public private(set) var loadError: String?

    /// The mail core.
    @ObservationIgnored private let service: MailService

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

    /// The first account's inbox, or its first mailbox; `nil` without accounts.
    public var defaultMailboxID: Int64? {
        for section in sections {
            if let inbox = section.mailboxes.first(where: { $0.kind == .inbox }) ?? section.mailboxes.first {
                return inbox.id
            }
        }
        return nil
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

    /// Mark a mailbox as selected. The caller loads its messages.
    ///
    /// - Parameter id: The mailbox id, or `nil` for none (search).
    public func select(_ id: Int64?) {
        selectedMailboxID = id
    }

    /// Load (or reload) accounts, mailboxes and counts off the main thread.
    ///
    /// Keeps the previous sections when loading fails.
    public func load() async {
        let service: MailService = self.service
        do {
            let loaded: [AccountSection] = try await Background.run { () throws -> [AccountSection] in
                try service.accounts().map { account in
                    AccountSection(
                        account: account,
                        mailboxes: MailboxOrdering.sorted(try service.mailboxes(accountId: account.id))
                    )
                }
            }
            sections = loaded
            loadError = nil
        } catch {
            loadError = "Could not load mailboxes: \(ErrorText.describe(error))"
        }
        hasLoaded = true
    }
}
