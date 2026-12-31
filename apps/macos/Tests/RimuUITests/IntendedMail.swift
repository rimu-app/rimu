import RimuCore

@testable import RimuUI

/// What somebody does in the tests of commands given in quick succession.
enum GivenStep: CustomStringConvertible {
    /// A key.
    case key(MailCommand)
    /// A click on a row that is seen.
    case click(UInt64, RowClick.Action)
    /// The tab of a conversation is chosen; `nil` for the mailbox tab.
    case tab(UInt64?)
    /// "Empty Trash…" of the unified Trash's menu, which counts before it asks.
    case emptyTrash
    /// The same, and its question is on screen before anything else happens.
    case emptyTrashQuestion
    /// Undo of a send, which opens the text in a window.
    case undoSend
    /// Undo of a reply sent from the box under the conversation in front, which opens there.
    case undoReply

    /// The name in a failure.
    var description: String {
        switch self {
        case .key(let command): return "\(command)"
        case .click(let row, let action): return "\(action) \(row)"
        case .tab(let conversation): return conversation.map { "tab \($0)" } ?? "mailbox tab"
        case .emptyTrash: return "Empty Trash"
        case .emptyTrashQuestion: return "Empty Trash, asked"
        case .undoSend: return "Undo Send"
        case .undoReply: return "Undo Send of a reply"
        }
    }
}

/// Which mail somebody means to lose, told from what they see and choose at
/// each press alone. It knows nothing of how the app gets there: a mistake
/// that the app makes at any speed is found by this, and not by comparing
/// a fast run with a slow one.
struct IntendedMail {
    /// The rows of the list, top first, without those that were moved.
    private(set) var rows: [UInt64]
    /// The rows of each list that a key brings: the Inbox, and what the filters leave of it.
    let lists: [MailCommand: [UInt64]]
    /// The messages of the rows and tabs that stand for more than one.
    private(set) var conversations: [UInt64: Set<UInt64>]
    /// The row with the cursor; `nil` when nothing was chosen in the list on screen.
    private(set) var cursor: UInt64?
    /// The rows that are selected for sure.
    private(set) var selected: Set<UInt64> = []
    /// The rows that can be selected too: it depends on whether what was
    /// given before was done at the press.
    private(set) var perhapsSelected: Set<UInt64> = []
    /// Where the steps of the selection started: one step back takes a row
    /// out again. `nil` when the last choice in the list was something else.
    private var stepStart: UInt64?
    /// The conversations in tabs, left first.
    private(set) var tabs: [UInt64]
    /// The conversation of the tab in front; `nil` for the mailbox tab.
    private(set) var front: UInt64?
    /// Whether the keys belong to something over the list: a picker, a question, another window.
    private(set) var isCovered: Bool = false
    /// Whether that is an editor, in a window or under the conversation,
    /// which a click elsewhere takes the keys from.
    private var isEditorComing: Bool = false
    /// The list that is still on screen when another one was asked for, and its cursor.
    private var leaving: (rows: [UInt64], cursor: UInt64?)?
    /// Whether rows are about to leave.
    private var isListChanging: Bool = false
    /// Whether every row is about to be selected: a click before that is
    /// done gives it up, and one after that changes it.
    private var isSelectingAll: Bool = false

    /// The messages that have to be gone from the Inbox.
    private(set) var gone: Set<UInt64> = []
    /// What the last command removed.
    private var removedLast: Set<UInt64> = []
    /// The messages that may be gone too; every other one has to be left.
    private(set) var perhapsGone: Set<UInt64> = []

    /// Start with what is on screen.
    ///
    /// - Parameters:
    ///   - rows: The rows.
    ///   - cursor: The row with the cursor.
    ///   - lists: The rows of the lists other than this one.
    ///   - conversations: The messages of rows that stand for more than one.
    ///   - tabs: The conversations in tabs.
    ///   - front: The one in front; `nil` for the mailbox tab.
    init(
        rows: [UInt64], cursor: UInt64?, lists: [MailCommand: [UInt64]], conversations: [UInt64: Set<UInt64>],
        tabs: [UInt64], front: UInt64?
    ) {
        self.rows = rows
        self.lists = lists
        self.cursor = cursor
        self.conversations = conversations
        self.tabs = tabs
        self.front = front
    }

    /// Follow a step.
    ///
    /// - Parameters:
    ///   - step: The step.
    ///   - isInSearch: Whether the list has search results.
    mutating func follow(_ step: GivenStep, isInSearch: Bool) {
        switch step {
        case .key(let command):
            if !isCovered {
                follow(command, isInSearch: isInSearch)
            }
        case .click(let row, let action):
            isCovered = isCovered && !isEditorComing
            follow(row, action)
        case .tab(let conversation):
            isCovered = isCovered && !isEditorComing
            front = conversation
        case .emptyTrash, .emptyTrashQuestion:
            isCovered = true
        case .undoSend, .undoReply:
            isCovered = true
            isEditorComing = true
        }
    }

    /// Follow a click on a row. The row is chosen in the list, which stays
    /// in front: a tab that was asked for before comes up behind it.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - action: What the click does.
    private mutating func follow(_ row: UInt64, _ action: RowClick.Action) {
        front = nil
        stepStart = nil
        let isSure: Bool = leaving == nil
        let rows: [UInt64] = leaving?.rows ?? rows
        let cursor: UInt64? = leaving?.cursor ?? cursor
        switch action {
        case .activate:
            self.cursor = row
            (selected, perhapsSelected) = isSure ? ([], []) : ([], [row])
        case .toggleSelection:
            if isSure, !isListChanging, !isSelectingAll, selected.contains(row) {
                selected.remove(row)
                perhapsSelected.remove(row)
                return
            }
            let known: Set<UInt64> = Set([row] + (cursor.map { [$0] } ?? []))
            perhapsSelected.formUnion(selected.union(known))
            if isSelectingAll {
                selected = known.subtracting([row])
            } else {
                selected = isSure ? (isListChanging ? [row] : known) : []
            }
        case .selectRange:
            let from: Int = cursor.flatMap(rows.firstIndex) ?? 0
            let end: Int = rows.firstIndex(of: row) ?? from
            let range: Set<UInt64> = Set(rows[min(from, end)...max(from, end)])
            perhapsSelected.formUnion(selected.union(range))
            selected = isSure ? (isListChanging || isSelectingAll ? [row] : range) : []
        case .openInTab:
            openTab(row)
        case .openInWindow:
            // Its first click chose the row; the window has its conversation too.
            self.cursor = row
            (selected, perhapsSelected) = isSure ? ([], []) : ([], [row])
        }
    }

    /// A conversation opens in a tab, in front.
    ///
    /// - Parameter row: Its row.
    private mutating func openTab(_ row: UInt64) {
        if !tabs.contains(row) {
            tabs.append(row)
        }
        front = row
    }

    /// Follow a key.
    ///
    /// - Parameters:
    ///   - command: Its command.
    ///   - isInSearch: Whether the list has search results.
    private mutating func follow(_ command: MailCommand, isInSearch: Bool) {
        switch command {
        case .archive, .trash, .spam:
            remove()
        case .snooze, .move:
            // The menu or picker takes the keys, when there is mail to act on.
            isCovered = front != nil || cursor != nil
        case .openCommandPalette:
            isCovered = true
        case .compose:
            isCovered = true
            isEditorComing = true
        case .reply, .replyAll, .forward:
            // What answers the conversation in front has the keys.
            isCovered = front != nil || cursor != nil
            isEditorComing = isCovered
        case .saveSearch:
            isCovered = isInSearch && front == nil
        case .next, .previous:
            guard front == nil else { return }
            stepStart = nil
            (selected, perhapsSelected) = ([], [])
            cursor = neighbour(command == .next ? 1 : -1)
        case .extendSelectionDown, .extendSelectionUp:
            guard front == nil, let to = neighbour(command == .extendSelectionDown ? 1 : -1) else { return }
            // From the cursor on, also when everything was selected.
            let start: UInt64 = stepStart ?? cursor ?? to
            let ends: [Int] = [start, to].compactMap(rows.firstIndex).sorted()
            let range: Set<UInt64> = Set(rows[ends[0]...ends[ends.count - 1]])
            perhapsSelected = stepStart == nil ? perhapsSelected.union(selected).union(range) : range
            selected = range
            stepStart = start
            cursor = to
        case .toggleSelection:
            guard front == nil, let cursor else { return }
            stepStart = nil
            perhapsSelected.remove(cursor)
            if selected.remove(cursor) == nil {
                selected.insert(cursor)
            }
        case .selectAll:
            guard front == nil else { return }
            stepStart = nil
            selected = Set(rows)
            isSelectingAll = true
        case .clearSearch:
            guard isInSearch, front == nil else { return }
            replaceList(by: .goToInbox)
        case .goToInbox:
            front = nil
            replaceList(by: command)
        case .filterUnread, .filterStarred, .filterAttachments:
            if !isInSearch {
                front = nil
                replaceList(by: command)
            }
        case .openInNewTab:
            if front == nil, let cursor {
                openTab(cursor)
            }
        case .closeTab:
            closeTab()
        case .undo:
            // What was removed last comes back; before that there was a star.
            gone.subtract(removedLast)
            removedLast = []
        case .label, .toggleStar, .markUnread, .markRead, .toggleRead, .focusSearch, .sync, .nextInThread, .previousInThread, .lastInThread, .firstInThread, .addAccount,
            .openInNewWindow, .openConversation, .showActivity, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveMessage, .showHeaders,
            .showRawMessage, .saveAllAttachments, .findInMessage, .findNextMatch, .findPreviousMatch:
            // Nothing else is chosen by it. The account has no labels.
            break
        }
    }

    /// The row beside the cursor, or the cursor's own at the ends.
    ///
    /// - Parameter delta: `1` for the one below, `-1` for the one above.
    /// - Returns: The row; the first one without a cursor.
    private func neighbour(_ delta: Int) -> UInt64? {
        guard let index = cursor.flatMap(rows.firstIndex) else {
            return rows.first
        }
        return rows[min(max(index + delta, 0), rows.count - 1)]
    }

    /// Another list comes: nothing is chosen in it.
    ///
    /// - Parameter command: What brings it.
    private mutating func replaceList(by command: MailCommand) {
        leaving = (rows, cursor)
        stepStart = nil
        rows = lists[command] ?? []
        conversations = [7: [1, 2, 7]]
        cursor = nil
        (selected, perhapsSelected) = ([], [])
    }

    /// The tab in front closes: the one to its left is in front, else the mailbox tab.
    private mutating func closeTab() {
        guard let closing = front, let index = tabs.firstIndex(of: closing) else {
            return
        }
        tabs.remove(at: index)
        front = index > 0 ? tabs[index - 1] : nil
    }

    /// Archive, Delete or Spam: the tab in front, the selection or the cursor's row goes.
    private mutating func remove() {
        var removed: Set<UInt64>
        if let tab = front {
            removed = [tab]
            closeTab()
        } else if !selected.isEmpty || !perhapsSelected.isEmpty {
            removed = selected
            perhapsGone.formUnion(messages(of: perhapsSelected))
            if let cursor, selected.isEmpty, perhapsSelected == [cursor] {
                removed = []
            }
        } else {
            removed = Set(cursor.map { [$0] } ?? [])
        }
        removedLast = messages(of: removed)
        gone.formUnion(removedLast)
        isListChanging = true
        stepStart = nil
        if let current = cursor, removed.contains(current), let index = rows.firstIndex(of: current) {
            cursor = rows[(index + 1)...].first { !removed.contains($0) } ?? rows[..<index].last { !removed.contains($0) }
        }
        rows.removeAll { removed.contains($0) }
        (selected, perhapsSelected) = ([], [])
    }

    /// The messages rows stand for.
    ///
    /// - Parameter rows: The rows.
    /// - Returns: The ids.
    private func messages(of rows: Set<UInt64>) -> Set<UInt64> {
        rows.reduce(into: []) { $0.formUnion(conversations[$1] ?? [$1]) }
    }
}
