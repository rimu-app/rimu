import Foundation

/// A quick reply box as it was when one of its controls was used. The task
/// of a click may run after Esc closed the box, or after it was opened
/// again, or left its reader for a compose window: it then no longer
/// belongs to what the user sees.
@MainActor
public struct QuickReplyPress {
    /// The box.
    let quick: QuickReplyModel
    /// Which opening of the box it was.
    private let opening: Int
    /// The sender and the recipients it showed, for its Send.
    let send: SendPress
    /// The conversation's newest message then, for "Reply to the latest instead".
    let newestID: UInt64?
    /// The message it answered, when that was known to have left the
    /// conversation: a mode chosen all the same still applies to it.
    let goneTargetID: UInt64?

    /// Take a box as it is now.
    ///
    /// - Parameter quick: The box.
    init(_ quick: QuickReplyModel) {
        self.quick = quick
        opening = quick.closings
        send = quick.compose.sendPress
        newestID = quick.newestID
        goneTargetID = quick.goneTargetID
    }

    /// Whether the box is open and neither closed nor left its reader since.
    var isCurrent: Bool {
        quick.isOpen && quick.closings == opening
    }
}

/// Where a quick reply was asked for, taken at the click: the task that
/// opens it may run when another conversation or tab is shown, another
/// message is focused or another reply is saved.
@MainActor
public struct QuickReplyPlace {
    /// The reader the click was in.
    weak var reader: ReaderModel?
    /// The conversation it showed.
    let threadID: Int64
    /// The message a reply without one of its own answers.
    var target: UInt64?
    /// The message the conversation was known not to have then
    /// (`ReaderModel.absentID`). One found missing later has left.
    var absentID: UInt64?
    /// Whether that is the message focused with `n`/`p`, which a draft is moved to.
    var showsFocus: Bool = false
    /// The reply being written there, open or closed.
    var reply: QuickReplyPress?
    /// Whether that reply's box was open; once Esc closed it the click is void.
    var wasOpen: Bool = false
    /// The saved reply the idle row showed when none was being written.
    var savedDraftID: Int64?
    /// Whether the idle row showed no reply at all: a saved one that
    /// appears later is not what the click was on.
    var showedNothing: Bool = false
    /// Whether Reply was chosen by its name in a row's menu. A begun reply
    /// that comes back then gets nothing that was typed: it may be to other
    /// people. In a window it is made a reply to the sender too.
    var isNamed: Bool = false

    /// Whether the reply that was being written is still the reader's:
    /// not sent, discarded or moved into a window, and not closed when it was open.
    var holdsReply: Bool {
        guard let reply else {
            return true
        }
        return reader?.quickReply === reply.quick && reply.quick.isEditing && (!wasOpen || reply.isCurrent)
    }
}

/// What Reply, Reply all or Forward answers, taken when the command is given.
public enum ReplyOrigin {
    /// The conversation open in a reader, in its quick reply box.
    case conversation(QuickReplyPlace)
    /// A message selected in the list with no conversation open, in a compose window.
    case message(UInt64)
    /// Nothing is selected.
    case nothing
}
