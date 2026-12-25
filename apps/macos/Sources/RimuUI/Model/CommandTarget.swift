import RimuCore

/// What a command acts on, taken when it is given: its task can begin after
/// another tab came forward or another row was selected.
struct CommandTarget {
    /// The open or highlighted conversation, if any.
    let row: MessageRow?
    /// The selected rows a command acts on instead (`AppModel.bulkTargets`).
    let selection: [MessageRow]?
    /// Where the command was given.
    let place: CommandPlace
    /// Whether a message window had the keyboard.
    let inMessageWindow: Bool
    /// The message selected in the Outbox, for a command given there.
    let outgoingID: Int64?
    /// What is open there, to print or to save.
    var open: OpenTarget?
    /// The find bar shown there, if any.
    var openFind: FindInMessageModel?
    /// The source window that has the keyboard, if one does.
    var sourceWindow: MessageSourceModel?

    /// Whether the command was given in the Outbox, which has its own
    /// meaning for some: not when a mail tab or a window was in front of it.
    var isInOutbox: Bool {
        !inMessageWindow && place.tab == nil && place.source == .outbox
    }

    /// Whether the row stands for its whole conversation, else for the one message.
    var wholeThread: Bool {
        switch place.scope {
        case .message:
            return false
        case .conversation:
            return true
        }
    }

    /// The rows the command acts on: the selection, else the one row.
    var rows: [MessageRow] {
        selection ?? row.map { [$0] } ?? []
    }
}

extension AppModel {
    /// What a command given now acts on.
    ///
    /// - Returns: The target.
    func commandTarget() -> CommandTarget {
        CommandTarget(
            row: actionRow, selection: bulkTargets,
            place: CommandPlace(tab: detached, source: list.source), inMessageWindow: messageWindows.focused != nil,
            outgoingID: outbox.selectedID, open: openTarget,
            openFind: openFind,
            sourceWindow: sources.focused)
    }
}
