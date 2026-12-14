import SwiftUI

/// The wording of sender rule changes.
public enum RemoteSenderText {
    /// The undo toast after a sender was removed in Settings › Remote content.
    ///
    /// - Parameter address: The sender's address.
    /// - Returns: "Removed <address>".
    public static func removed(_ address: String) -> String {
        "Removed \(address)"
    }
}

/// What the Figma "Undo toast" (component 5:88) shows for an offer: the
/// leading icon (icon/check in status/success after a sender or a mail
/// rule was removed or a draft discarded,
/// icon/send in text/secondary while sending, none after archive or a flag
/// change) and the "z" keycap.
struct UndoToastStyle: Equatable {
    /// The keycap after "Undo" with the Gmail keys.
    static let key: String = "z"

    /// The keycap after "Undo" in a preset: Gmail's `z`, else `⌘Z`.
    ///
    /// - Parameter preset: The preset in use.
    /// - Returns: The key cap text.
    static func key(in preset: KeymapPreset) -> String {
        switch preset {
        case .gmail: return key
        case .appleMail, .outlook: return MailCommand.undo.shortcutLabel(in: preset)
        }
    }

    /// The leading icon, if any.
    let icon: Icon?
    /// The icon's line colour.
    let iconColor: Color

    /// The style for an offer.
    ///
    /// - Parameter offer: The offer.
    init(offer: UndoOffer) {
        switch offer.kind {
        case .remoteSender, .senderBlock, .senderAddress, .draftDiscarded, .themeRemoved, .ruleRemoved,
            .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze, .scheduledSend, .done,
            .folderCreated, .folderRenamed, .folderDeleted:
            icon = .check
            iconColor = Palette.success
        case .send:
            icon = .send
            iconColor = Palette.textSecondary
        case .move, .flag, .outgoingCancelled:
            icon = nil
            iconColor = Palette.textSecondary
        }
    }

    /// Whether an offer's bar has "Undo" and its keycap: every offer but one
    /// that only says something was done.
    ///
    /// - Parameter offer: The offer.
    /// - Returns: `false` for `Kind.done`.
    static func offersUndo(_ offer: UndoOffer) -> Bool {
        switch offer.kind {
        case .done:
            return false
        case .move, .flag, .send, .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled, .draftDiscarded,
            .themeRemoved, .ruleRemoved, .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze,
            .scheduledSend, .folderCreated, .folderRenamed, .folderDeleted:
            return true
        }
    }

    /// Whether an offer shows in the Settings window (where its action was
    /// taken) rather than in the main window.
    ///
    /// - Parameter offer: The offer.
    /// - Returns: `true` for a removed sender rule, sender address, theme or mail rule.
    static func showsInSettings(_ offer: UndoOffer) -> Bool {
        switch offer.kind {
        case .remoteSender, .senderAddress, .themeRemoved, .ruleRemoved:
            return true
        case .senderBlock(_, _, let inSettings):
            return inSettings
        case .move, .flag, .send, .outgoingCancelled, .draftDiscarded, .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer,
            .snooze, .unsnooze, .scheduledSend, .done, .folderCreated, .folderRenamed, .folderDeleted:
            return false
        }
    }
}
