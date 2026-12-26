import Foundation
import RimuCore

/// Messages whose Undo had to be given up in the same way: one row in the
/// Activity log and one toast.
struct LostUndoGroup: Equatable, Sendable {
    /// What was to happen to the messages.
    let action: LostUndoAction
    /// The name of the folder they were to go back to, or of the label.
    let target: String
    /// The name of the folder they are in now, for a move, if they are in one.
    let foundIn: String?
    /// Their subjects, one for each message.
    let subjects: [String]
}

extension ActivityEvents {
    /// How many subjects the details of a lost Undo show; the others are counted.
    static let lostUndoSubjects: Int = 5

    /// Put the messages of lost Undos together that were to go to the same
    /// place from the same place.
    ///
    /// - Parameters:
    ///   - lost: The lost Undos of one account, one for each message.
    ///   - mailboxes: The account's folders and labels, for their names. A
    ///     target that is not among them goes by its name on the server.
    /// - Returns: The groups, in the order their first message comes; a
    ///   message counts once in each.
    static func lostUndoGroups(_ lost: [LostUndoInfo], mailboxes: [MailboxInfo]) -> [LostUndoGroup] {
        /// What the messages of a group have in common.
        struct Key: Hashable {
            /// What was to happen.
            let action: LostUndoAction
            /// The mailbox the messages are in now.
            let foundIn: Int64?
            /// The target's id.
            let target: Int64?
            /// The target's name, which tells deleted ones apart.
            let targetName: String
        }
        /// The sidebar's name of a mailbox, if it is known.
        func title(_ mailboxID: Int64?) -> String? {
            mailboxes.first { $0.id == mailboxID }.map(MailboxOrdering.sidebarTitle(of:))
        }
        var order: [Key] = []
        var messages: [Key: [LostUndoInfo]] = [:]
        for undo in lost {
            let key: Key = Key(
                action: undo.action, foundIn: undo.foundIn, target: undo.target, targetName: undo.targetName)
            if messages[key] == nil {
                order.append(key)
            }
            if messages[key]?.contains(where: { $0.messageId == undo.messageId }) != true {
                messages[key, default: []].append(undo)
            }
        }
        return order.map { key in
            LostUndoGroup(
                action: key.action,
                target: title(key.target)
                    ?? (key.targetName.uppercased() == "INBOX" ? "Inbox" : MailboxOrdering.folderTitle(of: key.targetName)),
                foundIn: title(key.foundIn), subjects: (messages[key] ?? []).map(\.subject))
        }
    }

    /// The entry for an accepted Undo that had to be given up: "Couldn't
    /// move 2 messages back to Inbox", with where the messages are now and
    /// their subjects as its details.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - group: The messages, at least one.
    ///   - now: The time to log.
    ///   - locale: The locale for the counts.
    /// - Returns: The entry.
    static func lostUndo(
        accountID: Int64, accountName: String, group: LostUndoGroup, now: Date, locale: Locale = .current
    ) -> ActivityEntry {
        let messages: String = ActivityFormat.messages(UInt64(group.subjects.count), locale: locale)
        let text: String
        switch group.action {
        case .moveBack:
            text = "Couldn't move \(messages) back to \(group.target)"
        case .removeLabel:
            text = "Couldn't remove label \(group.target) from \(messages)"
        case .addLabel:
            text = "Couldn't add label \(group.target) back to \(messages)"
        }
        var lines: [String] = group.subjects.prefix(lostUndoSubjects).map(subjectLine)
        if group.subjects.count > lines.count {
            lines.append("+\(ActivityFormat.count(UInt64(group.subjects.count - lines.count), locale: locale)) more")
        }
        return ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .error, text: text, result: nil,
            detail: ActivityErrorDetail(
                host: group.foundIn.map { "still in \($0)" }, message: lines.joined(separator: "\n"), fixable: false))
    }

    /// A subject on one line, as the lists show it.
    ///
    /// - Parameter subject: The subject.
    /// - Returns: The text; "(no subject)" for an empty one.
    private static func subjectLine(_ subject: String) -> String {
        let line: String = subject.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? "(no subject)" : line
    }
}
