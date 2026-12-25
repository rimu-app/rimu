import Foundation
import RimuCore

/// Which of the window's panes speak when there is nothing to show, so that
/// one state is told once (Figma "No account yet" and "No search results").
extension AppModel {
    /// Whether the mailboxes were read and there is no account: the list
    /// offers Add Account, and the reading pane, the status line and the
    /// counts stay empty. `false` when reading them failed, which is told instead.
    var hasNoAccount: Bool {
        sidebar.hasLoaded && sidebar.sections.isEmpty && sidebar.loadError == nil
    }

    /// Whether the reading pane shows nothing at all while no message is
    /// open: without an account, and for a search that has found nothing,
    /// which the list says. After a failed search it keeps its own text.
    var keepsEmptyReaderQuiet: Bool {
        hasNoAccount || (list.isSearch && list.rows.isEmpty && list.loadError == nil)
    }

    /// Whether a unified mailbox's sidebar row is drawn selected: the
    /// selection, or All inboxes while there is no account and nothing was chosen.
    ///
    /// - Parameter kind: The unified mailbox.
    /// - Returns: Whether it is selected.
    func isSmartRowSelected(_ kind: SmartMailbox) -> Bool {
        if hasNoAccount && list.source == .none {
            return kind == .allInboxes
        }
        return sidebar.selection == .smart(kind)
    }

    /// The count a unified mailbox's sidebar row shows: what is snoozed for
    /// Snoozed, else what is unread; 0, which is not drawn, without an account.
    ///
    /// - Parameter smart: The unified mailbox.
    /// - Returns: The count.
    func smartRowCount(_ smart: SmartMailboxInfo) -> UInt32 {
        guard !hasNoAccount else {
            return 0
        }
        return smart.kind == .snoozed ? smart.total : smart.unread
    }
}
