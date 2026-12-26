import Foundation
import RimuCore

/// What the Spam command does for a set of conversations: "Move to Spam"
/// outside a Spam folder, "Not Spam" (back to the Inbox) inside one. Pure.
public enum SpamAction: Equatable, Sendable {
    /// Move to the account's Spam folder.
    case moveToSpam
    /// Move from the Spam folder to the account's Inbox.
    case notSpam

    /// The command's wording: in menus, the palette and the toolbar's tooltip.
    public var title: String {
        switch self {
        case .moveToSpam: return "Move to Spam"
        case .notSpam: return "Not Spam"
        }
    }

    /// The title under the button's icon, where titles show.
    public var caption: String {
        switch self {
        case .moveToSpam: return "Spam"
        case .notSpam: return "Not Spam"
        }
    }

    /// The undo bar's wording for one conversation or message.
    public var doneLabel: String {
        switch self {
        case .moveToSpam: return "Moved to Spam"
        case .notSpam: return "Moved to Inbox"
        }
    }

    /// The mailbox kind the mail goes to.
    public var destination: MailboxKind {
        switch self {
        case .moveToSpam: return .junk
        case .notSpam: return .inbox
        }
    }

    /// Why nothing can be done, for the palette and tooltips.
    public static let noSpamFolder: String = "This account has no Spam folder"

    /// What the command does for rows, and whether it can.
    ///
    /// Every row in a Spam folder: "Not Spam". None in one: "Move to Spam".
    /// A mix cannot be acted on, nor a row without a mailbox, nor one whose
    /// account lacks the destination (no Spam folder).
    ///
    /// - Parameters:
    ///   - rows: The conversations.
    ///   - sections: The accounts with their mailboxes.
    /// - Returns: The action (Move to Spam for no rows or a mix, so the
    ///   wording stays put) and whether it is enabled.
    public static func resolve(rows: [MessageRow], in sections: [AccountSection]) -> (action: SpamAction, enabled: Bool) {
        /// The account section owning a mailbox.
        func section(of mailboxID: Int64) -> AccountSection? {
            sections.first { $0.mailboxes.contains { $0.id == mailboxID } }
        }
        var inSpam: Int = 0
        var located: [(AccountSection, MailboxInfo)] = []
        for row in rows {
            guard let mailboxID = row.mailboxId, let owner = section(of: mailboxID),
                let mailbox = owner.mailboxes.first(where: { $0.id == mailboxID })
            else {
                continue
            }
            located.append((owner, mailbox))
            if mailbox.kind == .junk {
                inSpam += 1
            }
        }
        let action: SpamAction = !rows.isEmpty && inSpam == rows.count ? .notSpam : .moveToSpam
        let uniform: Bool = inSpam == 0 || inSpam == rows.count
        let reachable: Bool = located.allSatisfy { owner, _ in
            owner.mailboxes.contains { $0.kind == action.destination }
        }
        return (action, !rows.isEmpty && located.count == rows.count && uniform && reachable)
    }
}
