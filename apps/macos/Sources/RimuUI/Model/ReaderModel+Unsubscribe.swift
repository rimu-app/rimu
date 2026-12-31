import Foundation

/// The "Unsubscribe" confirmation popover of a message's sender row: one at
/// a time, never with another popover of the reader.
extension ReaderModel {
    /// Open the confirmation popover of a message, or close it when it is
    /// open; the trackers popover, the (i) popover and the translation menu close.
    ///
    /// - Parameter messageID: The message whose link was clicked.
    public func toggleUnsubscribe(for messageID: UInt64) {
        unsubscribePopover = unsubscribePopover == messageID ? nil : messageID
        trackersPopover = nil
        signingPopover = nil
        encryptionPopover = nil
        whyPopover = nil
        remoteContentPopover = nil
        translationMenu = nil
        inviteMenu = nil
        messageMenu = nil
    }

    /// Close the confirmation popover (Esc, a click outside it, or its button).
    public func closeUnsubscribe() {
        unsubscribePopover = nil
    }
}
