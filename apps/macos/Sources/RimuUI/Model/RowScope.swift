/// What one list row stands for when a command acts on it. It is settled
/// where the command is given (`CommandPlace.scope`) and holds from there
/// through the plan and the confirmation to the change itself, for one row
/// as for several.
enum RowScope: Equatable, Sendable {
    /// The one message (a search result).
    case message
    /// The message's whole conversation (a mailbox's row, a mail tab, a message window).
    case conversation

    /// The rows counted in words.
    ///
    /// - Parameter count: How many rows.
    /// - Returns: "1 message", "3 conversations" and the like.
    func counted(_ count: Int) -> String {
        switch self {
        case .message:
            return "\(count) message\(count == 1 ? "" : "s")"
        case .conversation:
            return "\(count) conversation\(count == 1 ? "" : "s")"
        }
    }
}

extension ListSource {
    /// What a row of the list stands for.
    var rowScope: RowScope {
        switch self {
        case .mailbox, .mailboxes, .smart:
            return .conversation
        case .search, .outbox, .none:
            return .message
        }
    }
}
