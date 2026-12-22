import RimuCore

/// What a reader asks the core for a conversation's messages: the mailbox
/// it counts as opened from decides whether mail in Trash or Junk is among
/// them. While that is undecided (a search hit is opened in a reader that
/// has its conversation from another mailbox), the read decides it.
struct ConversationQuery: Equatable, Sendable {
    /// The conversation.
    let threadID: Int64
    /// The message of the row it is opened from.
    let openedMessage: UInt64
    /// The mailbox it counts as opened from; `nil` for where that message is.
    let openedFrom: Int64?
    /// The message that must be shown from `openedFrom` for that to stay;
    /// `nil` when the mailbox is decided.
    let undecidedHit: UInt64?
    /// The mailbox it counts as opened from when that message is not shown.
    let otherwiseFrom: Int64?

    /// What the core answered.
    struct Answer: Sendable {
        /// The messages, oldest first.
        let messages: [MessageRow]
        /// Whether they are those of `otherwiseFrom`.
        let isOtherwise: Bool
    }

    /// Read the messages; call it off the main thread.
    ///
    /// - Parameter service: The mail core.
    /// - Returns: The messages, and from where they were read.
    /// - Throws: The core's error; nothing is decided then.
    func read(_ service: MailService) throws -> Answer {
        let messages: [MessageRow] = try service.threadMessages(
            threadId: threadID, openedMessage: openedMessage, openedFrom: openedFrom)
        guard let undecidedHit, !messages.contains(where: { $0.id == undecidedHit }) else {
            return Answer(messages: messages, isOtherwise: false)
        }
        let others: [MessageRow] = try service.threadMessages(
            threadId: threadID, openedMessage: openedMessage, openedFrom: otherwiseFrom)
        return Answer(messages: others, isOtherwise: true)
    }
}
