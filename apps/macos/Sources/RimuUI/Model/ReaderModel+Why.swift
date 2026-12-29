import Foundation

/// The (i) popover of the remote content note (Figma "Remote content note",
/// States "Blocked unverified" and "Loaded once unverified"): why "Always for
/// this sender" is not offered. Open for one message at a time; Esc, a click
/// away, another conversation or an empty reader close it, and so does
/// opening a trackers popover.
extension ReaderModel {
    /// Open a message's (i) popover, or close it when it is the one open (a
    /// click on the note's (i) button). Opening another message's closes the
    /// first; an open trackers popover or translation menu closes too.
    ///
    /// - Parameter messageID: The message whose note was clicked.
    public func toggleWhy(for messageID: UInt64) {
        whyPopover = whyPopover == messageID ? nil : messageID
        trackersPopover = nil
        signingPopover = nil
        encryptionPopover = nil
        remoteContentPopover = nil
        translationMenu = nil
        unsubscribePopover = nil
        inviteMenu = nil
        messageMenu = nil
    }

    /// Close the (i) popover (Esc or a click outside it).
    public func closeWhy() {
        whyPopover = nil
    }
}
