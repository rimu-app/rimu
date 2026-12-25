import Foundation
import RimuCore

/// A list row that is to open in a tab or a window, as it was at the click.
struct OpenedRow {
    /// The row.
    let row: MessageRow
    /// The message to expand, for a search result; `nil` for a conversation.
    let hit: UInt64?
    /// The words of the search it is opened from.
    let highlight: SearchHighlight?
}

/// Mail tabs: opening conversations in their own tabs, and what the active
/// tab means for actions, replies, reading and titles.
extension AppModel {
    /// The row actions, replies and the palette act on: the row of the message
    /// window with the keyboard, else the shown mail tab's, else the selected list row.
    var actionRow: MessageRow? {
        if let tab = detached {
            return tab.reader.state.row
        }
        return list.selectedRow
    }

    /// The account of the mailbox the list shows, if it shows one account's
    /// mailbox (a smart mailbox or search spans accounts: `nil`). Picks the
    /// download banner when several accounts download at once.
    public var listAccountID: Int64? {
        switch list.source {
        case .mailbox(let id):
            return sidebar.account(owning: id)?.id
        case .mailboxes(let ids):
            return ids.first.flatMap { sidebar.account(owning: $0)?.id }
        case .smart, .search, .outbox, .none:
            return nil
        }
    }

    /// The reader commands act on: that of the message window with the
    /// keyboard, else the shown mail tab's, else the mailbox tab's.
    public var activeReader: ReaderModel {
        detached?.reader ?? reader
    }

    /// The toolbar title: the subject in a mail tab, else the mailbox tab's title.
    public var toolbarTitle: String {
        if let tab = tabs.active {
            return tab.title
        }
        return mailboxTabTitle
    }

    /// The mailbox tab's title: the selected mailbox's ("Work · Invoices"),
    /// the result count of a search ("Search" while there are none, which the
    /// list says), "All inboxes" without an account, or "Rimu" with nothing selected.
    public var mailboxTabTitle: String {
        switch list.source {
        case .none:
            return hasNoAccount ? SmartMailboxText.title(of: .allInboxes) : "Rimu"
        case .search:
            guard let total = list.searchTotal, total > 0 else {
                return "Search"
            }
            return total == 1 ? "1 result" : "\(total) results"
        case .smart, .mailbox, .mailboxes, .outbox:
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
        case .outbox:
            return .outbox
        case .mailboxes(let ids):
            // A parent label: the tag (labels) or folder icon of its account.
            let usesLabels: Bool = ids.first.flatMap { sidebar.account(owning: $0) }?.usesLabels ?? false
            return usesLabels ? .tag : .folder
        }
    }

    /// `⌘ Enter`: open the selected search result in a new tab, like `⇧O`.
    ///
    /// - Returns: `true` when a search result is selected in the mailbox tab
    ///   (the tab opens); `false` leaves the key to the rest of the window.
    public func openSelectedResultInTab() -> Bool {
        guard list.isSearch, tabs.active == nil, list.selectedID != nil else {
            return false
        }
        start(.openInNewTab)
        return true
    }

    /// Open a list row's conversation in a new mail tab (Shift+O, Option-click),
    /// or show the tab that already shows that conversation. A conversation
    /// row expands as in the reading pane (the first unread, else the newest);
    /// a search hit opens its conversation with the hit expanded. Expanded
    /// messages are marked read.
    ///
    /// - Parameter rowID: The list row.
    public func openInNewTab(_ rowID: UInt64) async {
        if let opened = rowToOpen(rowID) {
            await openInNewTab(opened)
        }
    }

    /// Carry out `openInNewTab` for a row taken with the click, which can
    /// have left the list by now.
    ///
    /// - Parameter opened: The row.
    func openInNewTab(_ opened: OpenedRow) async {
        let row: MessageRow = opened.row
        noteChoice(.front)
        if let existing = tabs.tab(forThread: row.threadId) {
            if mayComeInFront {
                tabs.activate(existing)
            }
            await openAgain(existing, from: row, expanding: opened.hit, highlight: highlight(of: opened))
            runningTurn?.arrive()
            return
        }
        notice = nil
        let tab: MailTab = MailTab(
            row: row, service: service, shownQuotes: { [general] in general.shownQuotes },
            translationTarget: { [translation] in translation.target },
            alwaysTranslated: { [translation] in translation.settings.alwaysLanguages },
            simplifies: { [simplified] in simplified.isSimplified($0) })
        tabs.append(tab, inFront: mayComeInFront)
        let load: ReaderLoad = tab.reader.beginShow(
            row, conversation: true, expanding: opened.hit, highlight: highlight(of: opened))
        // The tab is about the conversation from here on.
        runningTurn?.arrive()
        await markExpandedRead(await tab.reader.finishShow(load), in: tab.reader)
    }

    /// Load a tab's or window's conversation as its row opened again has it,
    /// when that can show other messages than before, or when a message to
    /// expand is not the one a new reply would answer: it is then, as in a
    /// new tab (`reopening`). A message to expand that is the one answered
    /// already is looked up in the store: other messages can have left since
    /// the last refresh. Something chosen in the reader meanwhile stands: this
    /// counts there from now on (`ReaderModel.choices`), not when it ends.
    /// Its quick reply stays; what is on screen stays too in every other
    /// case, with the focus on the message to expand.
    ///
    /// - Parameters:
    ///   - tab: The tab or window that shows the conversation.
    ///   - row: The row.
    ///   - hit: The message to expand; `nil` for a conversation row.
    ///   - highlight: The words of the search it is opened from, if any.
    func openAgain(
        _ tab: MailTab, from row: MessageRow, expanding hit: UInt64?, highlight: SearchHighlight? = nil
    ) async {
        tab.choices += 1
        let reader: ReaderModel = tab.reader
        reader.noteChoice()
        var needed: ReaderOpening? = reopening(row, expanding: hit, in: reader)
        if needed == nil, let hit {
            let choices: Int = reader.choices
            needed = await reopeningAfterChange(row, in: reader)
            guard choices == reader.choices else {
                return
            }
            if needed == nil {
                await markExpandedRead(await reader.expand(hit, isChoice: false), in: reader)
            }
        }
        if let needed {
            await markExpandedRead(
                await tab.load(
                    row, expanding: hit, highlight: highlight, opening: needed, isChoice: false), in: reader)
        }
    }

    /// How a conversation opened from a row is loaded again in the reader
    /// that shows it. From Trash or Junk it has what is there, and from
    /// elsewhere it has not. From a row with no known mailbox (its move
    /// waits for the server) it has what is where the row's message is.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - hit: The message to expand; `nil` for a conversation row.
    ///   - reader: The reader that shows its conversation.
    /// - Returns: `nil` when the reader can stay as it is.
    private func reopening(_ row: MessageRow, expanding hit: UInt64?, in reader: ReaderModel) -> ReaderOpening? {
        let isAnswered: Bool = hit.map(reader.answers) ?? true
        let unlessAnswered: ReaderOpening? = isAnswered ? nil : .asBeforeIfShown
        switch (row.mailboxId, reader.openedFrom) {
        case (nil, nil):
            return row.id != reader.state.row?.id ? .ofRow : unlessAnswered
        case (nil, let before?):
            return holdsThrownAway(before) ? .ofRow : unlessAnswered
        case (_?, nil):
            return .ofRow
        case (let mailbox?, let before?):
            let showsOther: Bool = mailbox != before && (holdsThrownAway(mailbox) || holdsThrownAway(before))
            return showsOther ? .ofRow : unlessAnswered
        }
    }

    /// How a conversation is loaded again when the store has other messages
    /// for it than its reader shows, which has not heard of a change yet.
    ///
    /// - Parameters:
    ///   - row: The row it is opened from, that of the message to expand.
    ///   - reader: The reader that shows it.
    /// - Returns: `nil` when they are the same. When they cannot be read the
    ///   reader stays as it is too, unless the row's move can have taken its
    ///   message out.
    private func reopeningAfterChange(_ row: MessageRow, in reader: ReaderModel) async -> ReaderOpening? {
        let service: MailService = self.service
        let query: ConversationQuery = reader.query(for: row)
        let stored: [UInt64]? = await Background.value { try? query.read(service).messages.map(\.id) }
        guard let stored else {
            return row.mailboxId == nil && reader.openedFrom != nil ? .asBeforeIfShown : nil
        }
        // A refresh can have expanded a newer message while this was read.
        return stored == reader.state.messages.map(\.id) && reader.answers(row.id) ? nil : .asBeforeIfShown
    }

    /// Whether a mailbox is a Trash or Junk.
    ///
    /// - Parameter mailboxID: The mailbox.
    /// - Returns: `false` also for one that is not listed (any more).
    private func holdsThrownAway(_ mailboxID: Int64) -> Bool {
        let kind: MailboxKind? = sidebar.mailbox(id: mailboxID)?.kind
        return kind == .trash || kind == .junk
    }

    /// The words to highlight in a conversation opened from a list row: the
    /// shown search's, unless the row was found by meaning alone (it matched
    /// no word) or the list is not a search.
    ///
    /// - Parameter row: The list row being opened.
    /// - Returns: The words, or `nil` for no highlight.
    func searchHighlight(for row: MessageRow) -> SearchHighlight? {
        list.isSearch && !row.meaningOnly ? list.searchHighlight : nil
    }

    /// A list row as it is now, to be opened in a tab or a window.
    ///
    /// - Parameter id: The row.
    /// - Returns: What opens; `nil` when it is not listed.
    func rowToOpen(_ id: UInt64) -> OpenedRow? {
        list.rows.first { $0.id == id }.map { row in
            OpenedRow(row: row, hit: list.showsConversations ? nil : row.id, highlight: searchHighlight(for: row))
        }
    }

    /// The words to highlight in a row's conversation, unless the search ended since.
    ///
    /// - Parameter opened: The row.
    /// - Returns: The words, or `nil` for no highlight.
    func highlight(of opened: OpenedRow) -> SearchHighlight? {
        list.isSearch ? opened.highlight : nil
    }

    /// The search has ended or changed: mail tabs and message windows opened
    /// from it drop its highlights (the mailbox tab's reader is closed by the
    /// same step).
    func endTabHighlights() async {
        for tab in conversationTabs {
            await tab.reader.endHighlight()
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
}

/// A tab key pressed with Command in the main window.
public enum TabKey: Equatable, Sendable {
    /// Cmd+1…9: show that tab (1 is the mailbox).
    case select(Int)
    /// Cmd+W: close the shown mail tab.
    case close
}
