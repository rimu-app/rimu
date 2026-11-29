import Foundation
import ShideCore

/// Mail tabs: opening messages in their own tabs, moving through their
/// threads, and what the active tab means for actions, replies and titles.
extension AppModel {
    /// The message actions, replies and the palette act on: the shown mail
    /// tab's message, else the selected list row.
    var actionRow: MessageRow? {
        if let tab = tabs.active {
            return tab.current
        }
        return list.selectedRow
    }

    /// Whether archive, trash and read changes act on a whole conversation:
    /// a mail tab opened from a conversation row, or a conversation list.
    var actsOnWholeThread: Bool {
        tabs.active?.isConversation ?? list.showsConversations
    }

    /// The reader on screen: the shown mail tab's, else the mailbox tab's.
    public var activeReader: ReaderModel {
        tabs.active?.reader ?? reader
    }

    /// The toolbar title: the subject in a mail tab, else the mailbox tab's title.
    public var toolbarTitle: String {
        if let tab = tabs.active {
            return tab.title
        }
        return mailboxTabTitle
    }

    /// The mailbox tab's title: the selected mailbox's ("Work · Invoices"),
    /// the result count of a search, or "Shide" with nothing selected.
    public var mailboxTabTitle: String {
        switch list.source {
        case .none:
            return "Shide"
        case .search:
            guard let total = list.searchTotal else {
                return "Search"
            }
            return total == 1 ? "1 result" : "\(total) results"
        case .smart, .mailbox:
            guard let selection = sidebar.selection else {
                return "Mailbox"
            }
            return sidebar.title(of: selection)
        }
    }

    /// The mailbox tab's icon: the selected mailbox's, the search icon for results.
    public var mailboxTabIcon: Icon {
        switch list.source {
        case .none:
            return .inbox
        case .search:
            return .search
        case .smart(let kind):
            return SmartMailboxText.icon(of: kind)
        case .mailbox(let id):
            guard let mailbox = sidebar.mailbox(id: id) else {
                return .inbox
            }
            let usesLabels: Bool = sidebar.account(owning: id)?.usesLabels ?? false
            return MailboxOrdering.icon(of: mailbox, usesLabels: usesLabels)
        }
    }

    /// Open a list row in a new mail tab (Shift+O, Cmd-click), or show the tab
    /// that already shows it. The shown message is marked read.
    ///
    /// - Parameter rowID: The list row.
    public func openInNewTab(_ rowID: UInt64) async {
        if let existing = tabs.tab(showing: rowID) {
            tabs.activate(existing)
            return
        }
        guard let row = list.rows.first(where: { $0.id == rowID }) else {
            return
        }
        notice = nil
        let tab: MailTab = MailTab(row: row, conversation: list.showsConversations, service: service)
        tabs.append(tab)
        await markTabRead(tab, await tab.load())
    }

    /// Show another message of the active tab's thread (a thread panel row).
    ///
    /// - Parameter messageID: The message.
    public func showInTab(_ messageID: UInt64) async {
        guard let tab = tabs.active else {
            return
        }
        await markTabRead(tab, await tab.show(messageID))
    }

    /// `n`/`p`: the next or previous message of the thread, in the active mail
    /// tab when there is one, else in the mailbox tab's conversation.
    ///
    /// - Parameter delta: Steps; positive moves to newer messages.
    func stepInThread(by delta: Int) async {
        if let tab = tabs.active {
            await markTabRead(tab, await tab.step(by: delta))
        } else {
            await markExpandedRead(await reader.focus(by: delta))
        }
    }

    /// Cmd+1…9 and Cmd+W from the main window.
    ///
    /// - Parameter key: The tab key.
    /// - Returns: `true` when it was used; `false` lets the key through (Cmd+W
    ///   on the mailbox tab then closes the window as before).
    public func handleTabKey(_ key: TabKey) -> Bool {
        switch key {
        case .select(let number):
            return tabs.select(number: number)
        case .close:
            return tabs.closeActive()
        }
    }

    /// Mark messages a mail tab showed read, without undo offers, then refresh
    /// the counts and the mailbox tab's list.
    ///
    /// - Parameters:
    ///   - tab: The tab.
    ///   - messages: The messages it expanded.
    func markTabRead(_ tab: MailTab, _ messages: [MessageRow]) async {
        let unread: [MessageRow] = messages.filter { !$0.isRead && $0.mailboxId != nil }
        guard !unread.isEmpty else {
            return
        }
        let service: MailService = self.service
        let targets: [(Int64, UInt64)] = unread.compactMap { row in row.mailboxId.map { ($0, row.id) } }
        let ids: [UInt64] = unread.map(\.id)
        tab.setRead(ids, read: true)
        do {
            try await Background.run {
                for (mailbox, message) in targets {
                    _ = try service.setRead(mailboxId: mailbox, messageId: message, read: true)
                }
            }
            await refreshAfterChange()
        } catch {
            tab.setRead(ids, read: false)
            notice = "Could not mark as read: \(ErrorText.describe(error))"
        }
    }
}

/// A tab key pressed with Command in the main window.
public enum TabKey: Equatable, Sendable {
    /// Cmd+1…9: show that tab (1 is the mailbox).
    case select(Int)
    /// Cmd+W: close the shown mail tab.
    case close
}
