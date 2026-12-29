import Foundation

/// The remote content popover of a message's sender row (Figma "42 ·
/// Quieter remote content note"): what an always-loaded sender's message
/// has in the place of the note's line. Open for one message at a time;
/// Esc, a click away, its "Stop", another conversation or an empty reader
/// close it, and so does opening another popover of the reader.
extension ReaderModel {
    /// Open a message's remote content popover, or close it when it is the
    /// one open (a click on the sender row's shield button). Opening
    /// another message's closes the first; any other popover of the reader closes.
    ///
    /// - Parameter messageID: The message whose button was clicked.
    public func toggleRemoteContent(for messageID: UInt64) {
        remoteContentPopover = remoteContentPopover == messageID ? nil : messageID
        trackersPopover = nil
        signingPopover = nil
        encryptionPopover = nil
        whyPopover = nil
        unsubscribePopover = nil
        translationMenu = nil
        inviteMenu = nil
        messageMenu = nil
    }

    /// Close the remote content popover (Esc, a click outside it, or its "Stop").
    public func closeRemoteContent() {
        remoteContentPopover = nil
    }
}
