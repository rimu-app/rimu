import Foundation
import RimuCore

/// Quick filters of the mailbox list (Figma "43 · Quick filters"): the
/// toolbar buttons and the commands that switch them.
extension AppModel {
    /// Whether the list takes quick filters: mailboxes and unified
    /// mailboxes, but not Drafts, search results or the Outbox.
    public var showsQuickFilters: Bool {
        switch list.source {
        case .mailbox(let id):
            return sidebar.mailbox(id: id)?.kind != .drafts
        case .mailboxes:
            return true
        case .smart(let kind):
            return Self.takesQuickFilters(kind)
        case .search, .outbox, .none:
            return false
        }
    }

    /// Whether the toolbar shows the filter buttons: the list takes filters
    /// and the toolbar's title is the mailbox's, not a mail tab's subject.
    /// Not without an account.
    public var showsQuickFilterButtons: Bool {
        tabs.active == nil && showsQuickFilters && !hasNoAccount
    }

    /// Whether a unified mailbox takes quick filters.
    ///
    /// - Parameter kind: The unified mailbox.
    /// - Returns: `false` for Drafts only.
    static func takesQuickFilters(_ kind: SmartMailbox) -> Bool {
        switch kind {
        case .drafts:
            return false
        case .allInboxes, .starred, .sent, .archive, .spam, .trash, .snoozed:
            return true
        }
    }

    /// Switch a quick filter on or off: the open conversation is closed and
    /// the list starts again from the top. Does nothing where the list takes
    /// no filters.
    ///
    /// - Parameter filter: The filter.
    public func toggleQuickFilter(_ filter: QuickFilter) async {
        guard showsQuickFilters else {
            return
        }
        var filters: Set<QuickFilter> = list.filters
        if filters.contains(filter) {
            filters.remove(filter)
        } else {
            filters.insert(filter)
        }
        noteChoice(.list)
        await changing(.list) {
            revealMailboxTab()
            reader.clear()
            await list.setFilters(filters)
            if list.filters == filters, list.loadError == nil {
                runningTurn?.arrive()
            }
        }
    }

    /// Carry out `toggleQuickFilter` from a click: commands given from now on
    /// wait for the list.
    ///
    /// - Parameter filter: The filter.
    /// - Returns: The task.
    @discardableResult
    func startTogglingFilter(_ filter: QuickFilter) -> Task<Void, Never> {
        noteChoice(.list)
        return startChanging(.list) { await self.toggleQuickFilter(filter) }
    }

    /// Why a filter command cannot run now.
    ///
    /// - Returns: The reason, or `nil` when the list takes filters.
    var quickFilterUnavailableReason: String? {
        showsQuickFilters ? nil : "Open a mailbox first"
    }
}
