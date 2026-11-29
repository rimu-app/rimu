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
    /// - Parameter tab: The new tab.
    public func append(_ tab: MailTab) {
        tabs.append(tab)
        active = tab
    }

    /// Show a mail tab.
    ///
    /// - Parameter tab: One of the open tabs; ignored otherwise.
    public func activate(_ tab: MailTab) {
        guard tabs.contains(where: { $0 === tab }) else {
            return
        }
        active = tab
    }

    /// Show the mailbox tab.
    public func selectMailbox() {
        active = nil
    }

    /// Show the tab with a Cmd-number: 1 is the mailbox, 2 the first mail tab,
    /// up to 8; 9 is always the last tab.
    ///
    /// - Parameter number: The number pressed with Command (1–9).
    /// - Returns: `true` when such a tab exists and is now shown.
    @discardableResult
    public func select(number: Int) -> Bool {
        if number == 9 {
            active = tabs.last
            return true
        }
        if number == 1 {
            active = nil
            return true
        }
        let index: Int = number - 2
        guard index >= 0, index < tabs.count else {
            return false
        }
        active = tabs[index]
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
    /// - Parameter tab: The tab.
    public func close(_ tab: MailTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else {
            return
        }
        tabs.remove(at: index)
        if active === tab {
            active = index > 0 ? tabs[index - 1] : nil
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
}
