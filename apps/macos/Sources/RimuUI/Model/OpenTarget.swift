import RimuCore

/// What is open where a command is given, for the commands that print, save
/// or search it: taken with the command (`CommandTarget`), so that they are
/// about it also when something else is opened before their task begins.
struct OpenTarget {
    /// The conversation or message.
    let row: MessageRow
    /// Its messages, oldest first; empty while the reading pane shows something else.
    let messages: [MessageRow]
    /// The message a reply would answer.
    let message: MessageRow
    /// The messages whose remote images are loaded on screen.
    let remoteAllowed: Set<UInt64>
    /// The attachments of `message`, as far as they are loaded.
    let attachments: [AttachmentInfo]
}

extension AppModel {
    /// What is open now; `nil` with nothing open, or several conversations selected.
    var openTarget: OpenTarget? {
        guard printUnavailableReason == nil, let row = actionRow else {
            return nil
        }
        let shown: ReaderModel = activeReader
        let messages: [ThreadMessage] = shown.state.row?.id == row.id ? shown.state.messages : []
        let message: MessageRow = messages.first { $0.id == shown.replyTargetID }?.message ?? row
        return OpenTarget(
            row: row, messages: messages.map(\.message), message: message, remoteAllowed: shown.remoteAllowed,
            attachments: shown.state.messages.first { $0.id == message.id }?.details?.attachments ?? [])
    }
}
