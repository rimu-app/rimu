import Foundation
import KitteCore

/// A row of a General pop-up menu.
public struct GeneralMenuRow: Equatable, Sendable {
    /// The label.
    public let title: String
    /// The account's position for its icon; `nil` for a row without one.
    public let dotIndex: Int?
    /// Whether it is the current value (it carries the check).
    public let isCurrent: Bool
}

/// Settings › General: the account for new mail, the undo-send delay and
/// their pop-up menus.
extension AppModel {
    /// The "New mail from" account: the chosen one while it exists, else
    /// the first account. New messages started in a view that spans
    /// accounts are written from it (`composeAccount`).
    public var newMailAccount: AccountInfo? {
        let accounts: [AccountInfo] = sidebar.accounts
        return accounts.first { $0.id == general.newMailAccountID } ?? accounts.first
    }

    /// Whether General shows "New mail from": only with a choice to make.
    public var showsNewMailAccountRow: Bool {
        sidebar.accounts.count >= 2
    }

    /// The rows of a General pop-up menu, in order.
    ///
    /// - Parameter menu: Which menu.
    /// - Returns: The accounts in sidebar order, or Off and the delays.
    public func generalMenuRows(_ menu: GeneralMenu) -> [GeneralMenuRow] {
        switch menu {
        case .newMailAccount:
            let current: Int64? = newMailAccount?.id
            return sidebar.accounts.enumerated().map { index, account in
                GeneralMenuRow(title: AccountText.name(of: account), dotIndex: index, isCurrent: account.id == current)
            }
        case .undoSend:
            return GeneralSettings.undoSendChoices.map { seconds in
                GeneralMenuRow(
                    title: GeneralSettings.undoSendTitle(seconds), dotIndex: nil,
                    isCurrent: seconds == general.undoSendSeconds)
            }
        }
    }

    /// Open a General pop-up menu with its current value highlighted, or
    /// close it when it is the open one (a click on its button).
    ///
    /// - Parameter menu: Which menu.
    public func toggleGeneralMenu(_ menu: GeneralMenu) {
        if settings.generalMenu?.menu == menu {
            settings.closeGeneralMenu()
            return
        }
        let rows: [GeneralMenuRow] = generalMenuRows(menu)
        settings.openGeneralMenu(menu, highlighted: rows.firstIndex(where: \.isCurrent) ?? 0)
    }

    /// Move the open menu's highlight (the arrow keys).
    ///
    /// - Parameter delta: +1 for down, -1 for up.
    public func moveGeneralMenuHighlight(by delta: Int) {
        guard let menu = settings.generalMenu?.menu else {
            return
        }
        settings.moveGeneralMenuHighlight(by: delta, count: generalMenuRows(menu).count)
    }

    /// Choose the highlighted row of the open menu (Return).
    public func chooseHighlightedGeneralMenuRow() {
        guard let state = settings.generalMenu else {
            return
        }
        chooseGeneralMenuRow(state.highlighted)
    }

    /// Choose a row of the open menu (a click, Return): store the value and
    /// close the menu. The undo-send delay applies to the next send.
    ///
    /// - Parameter index: The row.
    public func chooseGeneralMenuRow(_ index: Int) {
        guard let menu = settings.generalMenu?.menu else {
            return
        }
        switch menu {
        case .newMailAccount:
            let accounts: [AccountInfo] = sidebar.accounts
            if accounts.indices.contains(index) {
                general.newMailAccountID = accounts[index].id
            }
        case .undoSend:
            if GeneralSettings.undoSendChoices.indices.contains(index) {
                general.undoSendSeconds = GeneralSettings.undoSendChoices[index]
            }
        }
        settings.closeGeneralMenu()
    }
}
