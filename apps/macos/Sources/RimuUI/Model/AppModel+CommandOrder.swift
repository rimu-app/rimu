import Foundation

/// How a command goes with one given before it that is still under way.
private enum CommandWait {
    /// It depends on nothing the other changes.
    case never
    /// It acts on the list, the cursor or what is open.
    case always
    /// It names where it goes, but follows what already waits.
    case behindWaiting
    /// It takes back what was done before it.
    case behindChanges
}

/// Keys can come faster than the core moves mail or a list loads, so a
/// command given while an earlier one still changes what it is to act on
/// waits for that one (`CommandOrder`).
extension AppModel {
    /// The turn whose command the current task carries out, while others wait for it.
    var runningTurn: CommandTurn? {
        CommandTurn.Scope.current.flatMap { $0.isRunning ? $0 : nil }
    }

    /// Whether a command given now has to wait.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - order: The order of the window it is given in.
    /// - Returns: `false` when nothing it depends on is under way.
    func mustWait(_ command: MailCommand, in order: CommandOrder) -> Bool {
        guard let running = order.running, dependsOnOrder(command) else {
            return false
        }
        switch Self.wait(of: command) {
        case .never:
            return false
        case .always:
            switch running.change {
            case .flags:
                return order.hasWaiting || Self.dependsOnMarks(command)
            case .rows, .selection, .list, .place, .cursor, .undone, nil:
                return true
            }
        case .behindWaiting:
            return order.hasWaiting
        case .behindChanges:
            return order.hasWaiting || running.isUndoable
        }
    }

    /// Whether a command comes out otherwise when a star or a read mark given
    /// before it is not stored yet: `s` twice takes it back, a mark finds no
    /// message that has left its mailbox, a conversation opens on its first
    /// unread message.
    ///
    /// - Parameter command: The command.
    /// - Returns: `false` for one that can go ahead.
    private static func dependsOnMarks(_ command: MailCommand) -> Bool {
        switch command {
        case .toggleStar, .markUnread, .markRead, .toggleRead, .archive, .trash, .spam, .openInNewTab, .openInNewWindow,
            .openConversation, .nextInThread, .previousInThread, .lastInThread, .firstInThread, .filterUnread,
            .filterStarred:
            return true
        case .next, .previous, .snooze, .move, .label, .focusSearch, .clearSearch, .undo, .sync, .compose, .reply,
            .replyAll, .forward, .openCommandPalette, .addAccount, .closeTab, .goToInbox, .showActivity, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch,
            .filterAttachments, .saveMessage, .showHeaders, .showRawMessage, .saveAllAttachments, .findInMessage,
            .findNextMatch, .findPreviousMatch:
            return false
        }
    }

    /// What a command that waits is to do to the undo history.
    ///
    /// - Parameter command: The command.
    /// - Returns: `.adds` also for one that may find nothing to do: that is not known yet.
    static func historyEffect(of command: MailCommand) -> HistoryEffect {
        switch command {
        case .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead:
            return .adds
        case .undo:
            return .takes
        case .next, .previous, .move, .label, .focusSearch, .clearSearch, .sync, .compose, .reply, .replyAll, .forward,
            .nextInThread, .previousInThread, .lastInThread, .firstInThread, .openCommandPalette, .addAccount,
            .openInNewTab, .openInNewWindow, .closeTab, .openConversation, .goToInbox, .showActivity, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch, .filterUnread,
            .filterStarred, .filterAttachments, .saveMessage, .showHeaders, .showRawMessage, .saveAllAttachments,
            .findInMessage, .findNextMatch, .findPreviousMatch:
            return .none
        }
    }

    /// Whether what a command does here has to do with the list, the cursor or what is open.
    ///
    /// - Parameter command: The command.
    /// - Returns: `false` for one a source window or a message file's
    ///   answers, one that does nothing in a message window, and Esc in the find bar.
    private func dependsOnOrder(_ command: MailCommand) -> Bool {
        !(sources.focused != nil && Self.actsOnSourceWindow(command))
            && messageFileUnavailableReason(command) == nil
            && !(command == .clearSearch && findToLeave != nil)
            && (messageWindows.focused == nil || Self.runsInMessageWindow(command))
    }

    /// How a command goes with one under way.
    ///
    /// - Parameter command: The command.
    /// - Returns: What it waits for.
    private static func wait(of command: MailCommand) -> CommandWait {
        switch command {
        case .compose, .focusSearch, .openCommandPalette, .sync, .addAccount, .showActivity, .saveSearch:
            return .never
        case .goToInbox:
            return .behindWaiting
        case .undo:
            return .behindChanges
        case .next, .previous, .archive, .trash, .spam, .snooze, .move, .label, .toggleStar, .markUnread, .markRead,
            .toggleRead, .clearSearch, .reply, .replyAll, .forward, .nextInThread, .previousInThread, .lastInThread,
            .firstInThread, .openInNewTab, .openInNewWindow, .closeTab, .openConversation, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveMessage, .showHeaders,
            .showRawMessage, .saveAllAttachments, .filterUnread, .filterStarred, .filterAttachments, .findInMessage,
            .findNextMatch, .findPreviousMatch:
            return .always
        }
    }

    /// What a command changes for the next one.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - target: What it acts on.
    /// - Returns: The change; `nil` for a command after which the next one
    ///   finds what it is to act on at once.
    func change(by command: MailCommand, on target: CommandTarget) -> TargetChange? {
        guard dependsOnOrder(command) else {
            return nil
        }
        switch command {
        case .label where !target.rows.allSatisfy(usesLabels):
            // It does nothing there.
            return nil
        case .archive, .trash, .spam, .snooze, .move, .label:
            // In the Outbox only Delete does something: it cancels.
            return target.isInOutbox && command != .trash ? nil : .rows(Set(target.rows.map(\.id)))
        case .selectAll:
            // A mail tab has no list.
            return target.place.tab == nil ? .selection : nil
        case .goToInbox, .clearSearch:
            return .list
        case .filterUnread, .filterStarred, .filterAttachments:
            return showsQuickFilters ? .list : nil
        case .closeTab:
            return .place
        case .openInNewTab:
            return target.place.tab == nil && target.row != nil ? .place : nil
        case .openInNewWindow:
            // Opened there, its message is marked read: the next mark comes after that.
            return target.place.tab == nil && target.row != nil ? .flags : nil
        case .undo:
            return .undone
        case .toggleStar, .markUnread, .markRead, .toggleRead:
            return target.isInOutbox || target.rows.isEmpty ? nil : .flags
        case .next, .extendSelectionDown:
            return stepNeedsMoreRows(command) ? .cursor : nil
        case .previous, .focusSearch, .sync, .compose, .reply, .replyAll, .forward, .nextInThread, .previousInThread,
            .lastInThread, .firstInThread, .openCommandPalette, .addAccount, .showActivity,
            .toggleSelection, .extendSelectionUp, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveSearch, .saveMessage, .showHeaders,
            .showRawMessage, .saveAllAttachments, .findInMessage, .findNextMatch, .findPreviousMatch, .openConversation:
            return nil
        }
    }

    /// Begin a turn for a command that changes something, or note the change
    /// for one that waited. Undo is for the whole app: given in a message
    /// window it holds back the main window's commands too, whose list and
    /// cursor it changes.
    ///
    /// - Parameters:
    ///   - change: What it changes.
    ///   - order: The order of the window it was given in.
    ///   - given: Its turn, when it waited.
    ///   - messages: The messages it changes, for one that is about others
    ///     than the rows that leave; `nil` when that is not known.
    /// - Returns: Its turn; `nil` for a star or a read mark given while
    ///   others wait for something that matters more to them.
    func takeTurn(
        _ change: TargetChange, in order: CommandOrder, as given: CommandTurn? = nil, messages: Set<UInt64>? = nil
    ) -> CommandTurn? {
        if given == nil, change == .flags, let running = order.running, running.change != .flags {
            return nil
        }
        let turn: CommandTurn = given ?? order.begin(change)
        note(turn, in: order, changes: change, messages: messages)
        turn.choice = choices.all
        if change == .undone, order !== commandOrder {
            let twin: CommandTurn = commandOrder.begin(change)
            note(twin, in: commandOrder, changes: change, messages: messages)
            turn.pair(with: twin)
        }
        return turn
    }

    /// Note what a turn changes, and where: at the place in front.
    ///
    /// - Parameters:
    ///   - turn: The turn.
    ///   - order: The order it is in.
    ///   - change: What it changes.
    ///   - messages: The messages, when they are known and not the rows that
    ///     leave. In a tab a row is its whole conversation.
    private func note(
        _ turn: CommandTurn, in order: CommandOrder, changes change: TargetChange, messages: Set<UInt64>? = nil
    ) {
        let place: WindowPlace = WindowPlace(tab: frontTab)
        var known: Set<UInt64>? = messages
        if case .rows(let leaving) = change {
            known = place.tab == nil ? leaving : leaving.union(self.messages(at: place))
        }
        order.note(turn, changes: change, at: place, messages: known)
    }

    /// Whether a command that is over, and did not say so itself
    /// (`CommandTurn.arrive`), ended where the user was going. One that
    /// opened a question or a picker did not: the keys after it are that one's.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - target: What it acted on.
    /// - Returns: `false` when the commands that wait for it are to be dropped.
    private func hasArrived(_ command: MailCommand, on target: CommandTarget) -> Bool {
        switch command {
        case .archive, .trash, .spam, .snooze, .move, .label:
            if target.isInOutbox {
                return !outbox.entries.contains { $0.id == target.outgoingID }
            }
            return target.rows.isEmpty
        case .selectAll, .goToInbox, .filterUnread, .filterStarred, .filterAttachments, .undo, .openInNewTab, .toggleStar,
            .markUnread, .markRead, .toggleRead, .next, .extendSelectionDown:
            return false
        case .clearSearch:
            return !list.isSearch && list.loadError == nil
        case .closeTab, .openConversation, .previous, .focusSearch, .sync, .compose, .reply, .replyAll, .forward,
            .nextInThread, .previousInThread, .lastInThread, .firstInThread, .openCommandPalette, .addAccount,
            .openInNewWindow, .showActivity, .toggleSelection, .extendSelectionUp, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown,
            .saveSearch, .saveMessage, .showHeaders, .showRawMessage, .saveAllAttachments, .findInMessage,
            .findNextMatch, .findPreviousMatch:
            return true
        }
    }

    /// Carry out a command that has a turn, and end that.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - origin: What Reply, Reply all and Forward answer.
    ///   - target: What every other command acts on.
    ///   - turn: Its turn.
    ///   - order: The order that is in.
    func run(
        _ command: MailCommand, from origin: ReplyOrigin?, on target: CommandTarget, as turn: CommandTurn, in order: CommandOrder
    ) async {
        await CommandTurn.Scope.$current.withValue(turn) { await carryOut(command, from: origin, on: target) }
        order.end(turn, arrived: hasArrived(command, on: target))
    }

    /// The order of the window a command was given in.
    ///
    /// - Parameter target: What the command acts on.
    /// - Returns: The message window's, also when that is closed by now, or the main window's.
    func order(for target: CommandTarget) -> CommandOrder {
        guard target.place.window.isMessageWindow, let tab = target.place.tab else {
            return commandOrder
        }
        return tab.commandOrder
    }

    /// Begin something that is no command but goes with those given before it
    /// as one does: now, or once they are over.
    ///
    /// - Parameters:
    ///   - command: The command it goes as.
    ///   - beginning: How it begins, with its turn when it waited; that ends then or with its task.
    /// - Returns: The task.
    @discardableResult
    func startInOrder(
        as command: MailCommand, _ beginning: @escaping @MainActor (CommandOrder, CommandTurn?) -> Task<Void, Never>
    ) -> Task<Void, Never> {
        let window: MailWindow = windowInFront
        let order: CommandOrder = messageWindows.focused?.commandOrder ?? commandOrder
        guard mustWait(command, in: order) else {
            return beginOnceLoaded(command, in: order, of: window, beginning)
        }
        let turn: CommandTurn = order.enqueue(historyEffect: Self.historyEffect(of: command)) { [self] turn in
            // It was meant for the window it was given in.
            guard windowInFront == window else {
                order.end(turn, arrived: false)
                return Task {}
            }
            return beginOnceLoaded(command, in: order, of: window, as: turn, beginning)
        }
        return Task { await turn.finished() }
    }

    /// Begin a command now, or, when it is about the messages of a
    /// conversation that is still being read, once they are there. What is
    /// given meanwhile waits for it, and a click drops it.
    ///
    /// - Parameters:
    ///   - command: The command it goes as.
    ///   - order: The order it is in.
    ///   - window: The window it was given in: it does not begin once that is closed.
    ///   - given: Its turn, when it waited.
    ///   - beginning: How it begins (`startInOrder`).
    /// - Returns: The task.
    private func beginOnceLoaded(
        _ command: MailCommand, in order: CommandOrder, of window: MailWindow, as given: CommandTurn? = nil,
        _ beginning: @escaping @MainActor (CommandOrder, CommandTurn?) -> Task<Void, Never>
    ) -> Task<Void, Never> {
        let shown: ReaderModel = commandTarget().place.tab?.reader ?? reader
        guard Self.needsMessages(command), dependsOnOrder(command), shown.isLoading else {
            return beginning(order, given)
        }
        let turn: CommandTurn = given ?? order.begin(.cursor)
        note(turn, in: order, changes: .cursor)
        let rowID: UInt64? = shown.state.row?.id
        return Task {
            await shown.finishedLoading()
            guard turn.goesOn, isOpen(window), shown.state.row?.id == rowID else {
                order.end(turn, arrived: false)
                return
            }
            if turn.isLeft {
                // It is about what was in front with its key.
                await WindowPlace.$left.withValue(turn.place) { beginning(order, turn) }.value
            } else if commandTarget().place.tab?.reader ?? reader === shown {
                await beginning(order, turn).value
            } else {
                order.end(turn, arrived: false)
            }
        }
    }

    /// Whether a command is about the messages of the open conversation, not
    /// only its row.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` for one that finds nothing to do while they are read.
    private static func needsMessages(_ command: MailCommand) -> Bool {
        switch command {
        case .nextInThread, .previousInThread, .lastInThread, .firstInThread, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown, .saveMessage,
            .showHeaders, .showRawMessage, .saveAllAttachments, .findInMessage:
            return true
        case .next, .previous, .archive, .trash, .spam, .snooze, .move, .label, .toggleStar, .markUnread, .markRead,
            .toggleRead, .focusSearch, .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward,
            .openCommandPalette, .addAccount, .openInNewTab, .openInNewWindow, .closeTab, .openConversation, .goToInbox,
            .showActivity, .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll, .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .findNextMatch, .findPreviousMatch:
            return false
        }
    }

    /// Begin something other than a command that changes what the next
    /// command acts on, such as a click in the sidebar: commands given from
    /// now on wait for it, also before its task runs.
    ///
    /// - Parameters:
    ///   - change: What it changes; `nil` for nothing anybody waits for.
    ///   - order: The order of the window it was given in; `nil` for the main window's.
    ///   - given: Its turn, when it waited.
    ///   - messages: The messages it changes (`takeTurn`).
    ///   - work: What to do; it says when it has arrived (`runningTurn`).
    /// - Returns: The task.
    @discardableResult
    func startChanging(
        _ change: TargetChange?, in order: CommandOrder? = nil, as given: CommandTurn? = nil, messages: Set<UInt64>? = nil,
        _ work: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let order: CommandOrder = order ?? commandOrder
        guard let change, let turn = takeTurn(change, in: order, as: given, messages: messages) else {
            let task: Task<Void, Never> = Task { await work() }
            given?.arrive()
            return task
        }
        return Task {
            await CommandTurn.Scope.$current.withValue(turn) { await work() }
            order.end(turn, arrived: false)
        }
    }

    /// Do something that changes what the next command acts on. Commands
    /// given meanwhile wait for it; within a command's own turn they do already.
    ///
    /// - Parameters:
    ///   - change: What it changes.
    ///   - work: What to do; it says when it has arrived (`runningTurn`).
    func changing(_ change: TargetChange, _ work: @MainActor () async -> Void) async {
        guard CommandTurn.Scope.current == nil else {
            await work()
            return
        }
        let order: CommandOrder = commandOrder
        let turn: CommandTurn = order.begin(change)
        note(turn, in: order, changes: change)
        turn.choice = choices.all
        await CommandTurn.Scope.$current.withValue(turn) { await work() }
        order.end(turn, arrived: false)
    }

    /// Whether what the current task is to bring in front may come there: not
    /// when something else was chosen after that was asked for.
    var mayComeInFront: Bool {
        guard let before = CommandTurn.Scope.current?.choice else {
            return true
        }
        return before == choices.all
    }

    /// Show the mailbox tab for a command that changes the list, unless
    /// something else was chosen after it was given.
    func revealMailboxTab() {
        if mayComeInFront {
            tabs.selectMailbox()
        }
    }

    /// Show a mailbox somebody chose in the sidebar. A command given right
    /// after that acts on nothing of the list left.
    ///
    /// - Parameter selection: The row.
    /// - Returns: The task.
    @discardableResult
    func startSelecting(_ selection: SidebarSelection) -> Task<Void, Never> {
        noteChoice(.list)
        return startChanging(.list) { await self.select(selection) }
    }

    /// Show the results of a saved search chosen in the sidebar, as `startSelecting` does a mailbox.
    ///
    /// - Parameter id: The saved search.
    /// - Returns: The task.
    @discardableResult
    func startSavedSearch(_ id: Int64) -> Task<Void, Never> {
        noteChoice(.list)
        return startChanging(.list) { await self.openSavedSearch(id) }
    }
}
