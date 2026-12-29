import Foundation
import RimuCore

/// What is left to do after the cursor moved: the part that waits, for the
/// core or for a message to be drawn. The cursor, the reading pane and the
/// selection are where the next command finds them already.
enum CursorMove {
    /// Nothing.
    case nothing
    /// Load the conversation of the row the cursor is on now.
    case row(RowOpening)
    /// Show the message the focus is on now, in this reader.
    case message(FocusMove, in: ReaderModel)
    /// Open this draft, of the row or child row the cursor is on now, in
    /// compose; the keys from now on are for that (`EditorsAhead.begin`).
    case draft(MessageRow, at: ListItem, editor: UUID)
}

/// A list row that began to open (`AppModel.beginShow`).
struct RowOpening {
    /// The row.
    let row: MessageRow
    /// Its conversation, which the reader is to load.
    let load: ReaderLoad
    /// Whether to mark the messages it expands read.
    let markRead: Bool
}

/// Moving the cursor. Keys can come faster than tasks run, so a command
/// that moves the cursor does so when it is given (`start`), and only the
/// loading is left to its task: the command after it acts on what it moved to.
extension AppModel {
    /// Move the cursor for a command given now, if that is what it does.
    ///
    /// - Parameter command: The command.
    /// - Returns: What is left to do (`finish`); `nil` for another command,
    ///   or one that `perform` has something else to do with here.
    func moveCursorNow(_ command: MailCommand) -> CursorMove? {
        let target: CommandTarget = commandTarget()
        guard messageFileUnavailableReason(command) == nil, !target.place.window.isMessageWindow || Self.runsInMessageWindow(command) else {
            return nil
        }
        if target.isInOutbox {
            if command == .next {
                outbox.move(1)
                return .nothing
            }
            if command == .previous {
                outbox.move(-1)
                return .nothing
            }
            return nil
        }
        guard !stepNeedsMoreRows(command) else {
            // The rows are read first: `carryOut` moves it.
            return nil
        }
        return moveCursor(command, in: target.place.tab?.reader ?? reader)
    }

    /// Whether `j` or `⇧j` stands on the last row read while the list goes
    /// on: the row it is going to has to be read first.
    ///
    /// - Parameter command: The command.
    /// - Returns: `false` for every other command, and at the end of the list.
    func stepNeedsMoreRows(_ command: MailCommand) -> Bool {
        guard command == .next || command == .extendSelectionDown, frontTab == nil, messageWindows.focused == nil,
            list.source != .outbox, !list.reachedEnd, let selection = list.selection
        else {
            return false
        }
        return command == .next ? list.neighbour(by: 1) == selection : list.rows.last?.id == list.selectedID
    }

    /// Read the rows a step needs (`stepNeedsMoreRows`).
    ///
    /// - Returns: Whether the step can be taken: not when they cannot be
    ///   read, or the user went somewhere else meanwhile.
    func readRowsForStep() async -> Bool {
        let turn: CommandTurn? = CommandTurn.Scope.current
        let isRead: Bool = await list.readOn()
        showListedRow()
        return isRead && turn?.goesOn ?? true
    }

    /// Move the cursor in the list, the focus in a conversation, the end of
    /// the selection, or the keyboard into the find bar.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - shown: The reader whose messages `n` and `p` go through.
    /// - Returns: What is left to do (`finish`); `nil` when the command moves nothing.
    func moveCursor(_ command: MailCommand, in shown: ReaderModel) -> CursorMove? {
        switch command {
        case .nextInThread, .previousInThread, .firstInThread, .lastInThread:
            noteChoice(in: shown)
        case .next, .previous, .toggleSelection, .extendSelectionDown, .extendSelectionUp, .openConversation, .findInMessage,
            .archive, .trash, .spam, .snooze, .move, .label, .toggleStar, .markUnread, .markRead, .toggleRead, .focusSearch,
            .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward, .openCommandPalette, .addAccount,
            .openInNewTab, .openInNewWindow, .closeTab, .goToInbox, .showActivity, .selectAll, .print,
            .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch, .filterUnread, .filterStarred, .filterAttachments, .saveMessage,
            .saveAllAttachments, .showHeaders, .showRawMessage, .findNextMatch, .findPreviousMatch:
            break
        }
        switch command {
        case .next:
            return step(by: 1)
        case .previous:
            return step(by: -1)
        case .nextInThread:
            return Self.focused(shown.moveFocus(by: 1), in: shown)
        case .previousInThread:
            return Self.focused(shown.moveFocus(by: -1), in: shown)
        case .firstInThread:
            return Self.focused(shown.moveFocus(end: .first), in: shown)
        case .lastInThread:
            return Self.focused(shown.moveFocus(end: .last), in: shown)
        case .toggleSelection:
            return list.selectedID.map(beginToggling) ?? .nothing
        case .extendSelectionDown:
            return beginExtending(by: 1)
        case .extendSelectionUp:
            return beginExtending(by: -1)
        case .openConversation:
            return beginOpeningSelected()
        case .findInMessage:
            // The bar comes up over the pane in front, or the keyboard goes back into its field.
            if findUnavailableReason == nil {
                shown.find.open()
            }
            return .nothing
        case .archive, .trash, .spam, .snooze, .move, .label, .toggleStar, .markUnread, .markRead, .toggleRead, .focusSearch,
            .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward, .openCommandPalette, .addAccount,
            .openInNewTab, .openInNewWindow, .closeTab, .goToInbox, .showActivity, .selectAll, .print,
            .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch, .filterUnread, .filterStarred, .filterAttachments, .saveMessage,
            .saveAllAttachments, .showHeaders, .showRawMessage, .findNextMatch, .findPreviousMatch:
            return nil
        }
    }

    /// Do what a move left to do. A row or a message that another one
    /// replaced meanwhile is not loaded.
    ///
    /// - Parameter move: The move.
    func finish(_ move: CursorMove) async {
        switch move {
        case .nothing:
            return
        case .row(let opening):
            await finishShow(opening)
        case .message(let arrival, let shown):
            await markExpandedRead(await shown.finishFocus(arrival), in: shown)
        case .draft(let message, let item, let editor):
            await EditorsAhead.$asked.withValue(editor) { await finishDraft(message, at: item) }
            editors.finish(editor)
        }
    }

    /// Select a list row and let the reader show that it loads, without
    /// waiting for it: see `show(_:markRead:child:isChoice:)`.
    ///
    /// - Parameters:
    ///   - id: The row, or `nil` to close the reader.
    ///   - markRead: Whether to mark the expanded messages read.
    ///   - child: A message of the row's conversation to select and expand; `nil` selects the row itself.
    ///   - isChoice: Whether somebody chose the row.
    /// - Returns: What is left to do.
    func beginShow(_ id: UInt64?, markRead: Bool, child: UInt64? = nil, isChoice: Bool = true) -> CursorMove {
        if isChoice {
            noteChoice(.list)
        }
        if let id, let child {
            list.selectChild(row: id, message: child)
        } else {
            list.select(id)
        }
        guard id != nil, let row = list.selectedRow else {
            reader.clear(isChoice: isChoice)
            return .nothing
        }
        notice = nil
        if firstSync?.isDone == true {
            firstSync = nil
        }
        // A search result is one message: open its whole conversation with that message expanded.
        let hit: UInt64? = list.showsConversations ? nil : row.id
        let load: ReaderLoad = reader.beginShow(
            row, conversation: true, expanding: child ?? hit, highlight: searchHighlight(for: row), isChoice: isChoice)
        return .row(RowOpening(row: row, load: load, markRead: markRead))
    }

    /// Load the conversation of a row that began to open.
    ///
    /// - Parameter opening: The row.
    private func finishShow(_ opening: RowOpening) async {
        let expanded: [MessageRow] = await reader.finishShow(opening.load)
        if opening.markRead {
            await markExpandedRead(expanded)
        }
        await clearReturned(opening.row)
        await list.loadMoreIfNeeded(near: opening.row.id)
        showListedRow()
    }

    /// Clear the selection and move the cursor by `delta` visible rows
    /// (through the children of expanded conversations). Nothing in a mail tab, which has no list.
    ///
    /// - Parameter delta: Steps; positive moves down.
    /// - Returns: What is left to do.
    private func step(by delta: Int) -> CursorMove {
        guard frontTab == nil else {
            return .nothing
        }
        noteChoice(.list)
        clearSelection()
        guard let target = list.neighbour(by: delta), target != list.selection else {
            return .nothing
        }
        switch target {
        case .conversation(let id):
            return beginShow(id, markRead: true)
        case .child(let row, let message):
            return beginShow(row, markRead: true, child: message)
        }
    }

    /// The rest of a move of the focus.
    ///
    /// - Parameters:
    ///   - arrival: Where the focus came to; `nil` when it stayed.
    ///   - shown: The reader.
    /// - Returns: What is left to do.
    private static func focused(_ arrival: FocusMove?, in shown: ReaderModel) -> CursorMove {
        arrival.map { .message($0, in: shown) } ?? .nothing
    }
}
