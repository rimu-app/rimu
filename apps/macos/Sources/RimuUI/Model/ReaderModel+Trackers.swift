import Foundation

/// The trackers popover of the remote content note (Figma 201:24144): open
/// for one message at a time; Esc, a click away, another conversation or an
/// empty reader close it.
extension ReaderModel {
    /// Open a message's trackers popover, or close it when it is the one open
    /// (a click on the note's trackers link). Opening another message's
    /// closes the first, and so does any other open popover of the reader.
    ///
    /// - Parameter messageID: The message whose note was clicked.
    public func toggleTrackers(for messageID: UInt64) {
        trackersPopover = trackersPopover == messageID ? nil : messageID
        whyPopover = nil
        signingPopover = nil
        encryptionPopover = nil
        remoteContentPopover = nil
        translationMenu = nil
        unsubscribePopover = nil
        inviteMenu = nil
        messageMenu = nil
    }

    /// Close the trackers popover (Esc or a click outside it).
    public func closeTrackers() {
        trackersPopover = nil
    }
}
