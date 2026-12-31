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
/// rule was removed or a draft discarded, in text/secondary after "Save
/// All…", "Copy as Markdown" or "Mark All as Read",
/// icon/send in text/secondary while sending, none after archive, a deletion or a flag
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
        case .remoteSender, .senderBlock, .senderAddress, .draftDiscarded, .themeRemoved, .ruleRemoved, .templateRemoved,
            .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze, .scheduledSend, .done,
            .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            icon = .check
            iconColor = Palette.success
        case .savedFiles, .copied, .markedAllRead:
            // Figma "Reading view, after Save All", "After copying" and "After Mark All as Read": the check in text/secondary.
            icon = .check
            iconColor = Palette.textSecondary
        case .send:
            icon = .send
            iconColor = Palette.textSecondary
        case .move, .flag, .deletedForGood, .outgoingCancelled:
            icon = nil
            iconColor = Palette.textSecondary
        }
    }

    /// Whether an offer's bar has "Undo" and its keycap: every offer but one
    /// that only says something was done.
    ///
    /// - Parameter offer: The offer.
    /// - Returns: `false` for `Kind.done`, `Kind.savedFiles` and `Kind.copied`.
    static func offersUndo(_ offer: UndoOffer) -> Bool {
        switch offer.kind {
        case .done, .savedFiles, .copied:
            return false
        case .move, .flag, .markedAllRead, .deletedForGood, .send, .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled, .draftDiscarded,
            .themeRemoved, .ruleRemoved, .templateRemoved, .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze,
            .scheduledSend, .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            return true
        }
    }

    /// The files an offer's bar shows in Finder with "Show in Finder" in
    /// place of "Undo"; `nil` for every offer but saved attachments.
    ///
    /// - Parameter offer: The offer.
    /// - Returns: The saved files.
    static func savedFiles(_ offer: UndoOffer) -> [URL]? {
        switch offer.kind {
        case .savedFiles(let files):
            return files
        case .move, .flag, .markedAllRead, .deletedForGood, .send, .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled, .draftDiscarded,
            .themeRemoved, .ruleRemoved, .templateRemoved, .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze,
            .scheduledSend, .done, .copied, .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            return nil
        }
    }

    /// Whether an offer shows in the Settings window (where its action was
    /// taken) rather than in the main window.
    ///
    /// - Parameter offer: The offer.
    /// - Returns: `true` for a removed sender rule, sender address, theme or mail rule.
    static func showsInSettings(_ offer: UndoOffer) -> Bool {
        switch offer.kind {
        case .remoteSender, .senderAddress, .themeRemoved, .ruleRemoved, .templateRemoved:
            return true
        case .senderBlock(_, _, let inSettings):
            return inSettings
        case .move, .flag, .markedAllRead, .deletedForGood, .send, .outgoingCancelled, .draftDiscarded, .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer,
            .snooze, .unsnooze, .scheduledSend, .done, .savedFiles, .copied, .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            return false
        }
    }
}
