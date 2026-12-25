import Foundation
import Observation

/// The main window's tabs: tab 1 is always the mailbox (list and reading
/// pane), then one tab per opened conversation, in opening order.
///
/// `active` is `nil` while the mailbox tab is shown. The tab bar is shown
/// only while at least one mail tab is open.
@MainActor
@Observable
public final class TabsModel {
    /// The mail tabs, in order (tab 2 onwards).
    public private(set) var tabs: [MailTab] = []
    /// The shown mail tab, or `nil` for the mailbox tab.
    public private(set) var active: MailTab?
    /// Counts the times a tab was chosen, also the one shown already, or
    /// the one shown was closed by hand: what was asked for before does not come in
    /// front of it (`OpeningMark`).
    @ObservationIgnored private(set) var choices: Int = 0

    /// Count a choice that brings the mailbox tab in front once its list is
    /// there: a tab still to be opened then stays behind it.
    func noteChoice() {
        choices += 1
    }
    /// Called when that happens.
    @ObservationIgnored var onChoice: (@MainActor () -> Void)?
    /// Whether the All tabs menu is open.
    public private(set) var isMenuOpen: Bool = false
    /// The menu row with the keyboard focus (0 is the mailbox tab).
    public private(set) var menuFocus: Int = 0

    /// Create an empty set of tabs (the mailbox tab only).
    public init() {}

    /// Whether the tab bar is shown: only with at least one mail tab.
    public var showsTabBar: Bool {
        !tabs.isEmpty
    }

    /// The open tab showing a conversation.
    ///
    /// - Parameter threadID: The conversation.
    /// - Returns: The tab, if any.
    public func tab(forThread threadID: Int64) -> MailTab? {
        tabs.first { $0.threadID == threadID }
    }

    /// Add a tab after the others and show it.
    ///
    /// - Parameters:
    ///   - tab: The new tab.
    ///   - inFront: Whether to show it; `false` when another was chosen meanwhile.
    public func append(_ tab: MailTab, inFront: Bool = true) {
        tabs.append(tab)
        if inFront {
            choose(tab)
        }
    }

    /// Show a mail tab.
    ///
    /// - Parameter tab: One of the open tabs; ignored otherwise.
    public func activate(_ tab: MailTab) {
        guard tabs.contains(where: { $0 === tab }) else {
            return
        }
        choose(tab)
    }

    /// Show the mailbox tab.
    public func selectMailbox() {
        choose(nil)
    }

    /// Show a tab, and count that when somebody chose it.
    ///
    /// - Parameters:
    ///   - tab: The mail tab; `nil` for the mailbox tab.
    ///   - isChoice: Whether it counts in `choices`, also the tab's own.
    private func choose(_ tab: MailTab?, isChoice: Bool = true) {
        choices += isChoice ? 1 : 0
        tab?.choices += isChoice ? 1 : 0
        active = tab
        if isChoice {
            onChoice?()
        }
    }

    /// Show the tab with a Cmd-number: 1 is the mailbox, 2 the first mail tab,
    /// up to 8; 9 is always the last tab.
    ///
    /// - Parameter number: The number pressed with Command (1–9).
    /// - Returns: `true` when such a tab exists and is now shown.
    @discardableResult
    public func select(number: Int) -> Bool {
        if number == 9 {
            choose(tabs.last)
            return true
        }
        if number == 1 {
            choose(nil)
            return true
        }
        let index: Int = number - 2
        guard index >= 0, index < tabs.count else {
            return false
        }
        choose(tabs[index])
        return true
    }

    /// The Cmd-number of a mail tab: 2 for the first up to 8, and 9 for the
    /// last tab (⌘9 always picks it).
    ///
    /// - Parameter tab: An open tab.
    /// - Returns: Its number, or `nil` when it has none (or is not open).
    public func shortcutNumber(of tab: MailTab) -> Int? {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else {
            return nil
        }
        if index == tabs.count - 1 {
            return 9
        }
        let number: Int = index + 2
        return number <= 8 ? number : nil
    }

    /// Close a mail tab. When it was shown, the tab to its left is shown (the
    /// mailbox tab for the first one).
    ///
    /// - Parameters:
    ///   - tab: The tab.
    ///   - isChoice: Whether it was closed by hand; `false` when its
    ///     conversation went.
    public func close(_ tab: MailTab, isChoice: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else {
            return
        }
        tabs.remove(at: index)
        // The tab's reader goes with it: its quick reply saves what it holds.
        tab.reader.dropQuickReply()
        if active === tab {
            choose(index > 0 ? tabs[index - 1] : nil, isChoice: isChoice)
        }
        if tabs.isEmpty {
            // No tab bar, so no menu either.
            isMenuOpen = false
        }
    }

    /// Close the shown mail tab (Cmd+W).
    ///
    /// - Returns: `false` on the mailbox tab, which cannot be closed (Cmd+W
    ///   then closes the window as before).
    @discardableResult
    public func closeActive() -> Bool {
        guard let active else {
            return false
        }
        close(active)
        return true
    }

    // MARK: All tabs menu

    /// The menu row of the shown tab (0 for the mailbox tab).
    public var activeIndex: Int {
        guard let active, let index = tabs.firstIndex(where: { $0 === active }) else {
            return 0
        }
        return index + 1
    }

    /// Open the All tabs menu with the keyboard focus on the shown tab.
    public func openMenu() {
        menuFocus = activeIndex
        isMenuOpen = true
    }

    /// Close the menu without switching (Esc, a click outside).
    public func closeMenu() {
        isMenuOpen = false
    }

    /// Move the keyboard focus (Up/Down), staying within the rows.
    ///
    /// - Parameter delta: Rows to move; positive moves down.
    public func moveMenuFocus(by delta: Int) {
        menuFocus = min(max(menuFocus + delta, 0), tabs.count)
    }

    /// Show the focused row's tab and close the menu (Return).
    public func chooseMenuFocus() {
        chooseMenuRow(menuFocus)
    }

    /// Show a row's tab and close the menu (a click on the row).
    ///
    /// - Parameter index: The row: 0 for the mailbox tab, then the mail tabs in order.
    public func chooseMenuRow(_ index: Int) {
        if index == 0 {
            choose(nil)
        } else if tabs.indices.contains(index - 1) {
            choose(tabs[index - 1])
        }
        isMenuOpen = false
    }

    /// Put the keyboard focus on a row (the pointer moved over it).
    ///
    /// - Parameter index: The row.
    public func focusMenuRow(_ index: Int) {
        menuFocus = min(max(index, 0), tabs.count)
    }
}
