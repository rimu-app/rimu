import Foundation

/// The "Change" menu of an answered invitation card (Accept, Maybe,
/// Decline): open for one message at a time; Esc, a click away, a chosen
/// row, another conversation or an empty reader close it, and opening
/// another popover of the reader closes it too.
extension ReaderModel {
    /// Open a message's Change menu, or close it when it is the one open (a
    /// click on "Change"); any other popover of the reader closes.
    ///
    /// - Parameter messageID: The message whose card's "Change" was clicked.
    public func toggleInviteMenu(for messageID: UInt64) {
        inviteMenu = inviteMenu == messageID ? nil : messageID
        trackersPopover = nil
        signingPopover = nil
        encryptionPopover = nil
        whyPopover = nil
        remoteContentPopover = nil
        unsubscribePopover = nil
        translationMenu = nil
        messageMenu = nil
    }

    /// Close the Change menu (Esc, a click outside it, a chosen row).
    public func closeInviteMenu() {
        inviteMenu = nil
    }
}
