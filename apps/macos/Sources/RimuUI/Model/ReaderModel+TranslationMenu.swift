import Foundation

/// The translation menu of a message's note (Figma "Message notes, one
/// line", 462:54648): "Always translate French" and "Never translate
/// French" behind the chevron, where the translation note shares the remote
/// content note's line. Open for one message at a time; Esc, a click away,
/// a chosen row, another conversation or an empty reader close it, and so
/// does opening a trackers or (i) popover.
extension ReaderModel {
    /// Open a message's translation menu, or close it when it is the one
    /// open (a click on the chevron). Opening another message's closes the
    /// first; an open trackers or (i) popover closes too.
    ///
    /// - Parameter messageID: The message whose chevron was clicked.
    public func toggleTranslationMenu(for messageID: UInt64) {
        translationMenu = translationMenu == messageID ? nil : messageID
        unsubscribePopover = nil
        signingPopover = nil
        encryptionPopover = nil
        trackersPopover = nil
        whyPopover = nil
        remoteContentPopover = nil
        inviteMenu = nil
        messageMenu = nil
    }

    /// Close the translation menu (Esc, a click outside it, a chosen row).
    public func closeTranslationMenu() {
        translationMenu = nil
    }
}
