import Foundation

/// The signature popover of a signed message (Figma "45 · Signed mail",
/// "Reading view, signature details"): who signed, or what is wrong. Open
/// for one message at a time; Esc, a click away, another conversation or an
/// empty reader close it, and so does opening any other popover of the
/// reader.
extension ReaderModel {
    /// Open a message's signature popover, or close it when it is the one
    /// open (a click on the mark after the sender's address). Opening
    /// another message's closes the first; any other popover of the reader
    /// closes.
    ///
    /// - Parameter messageID: The message whose mark was clicked.
    public func toggleSigning(for messageID: UInt64) {
        signingPopover = signingPopover == messageID ? nil : messageID
        encryptionPopover = nil
        trackersPopover = nil
        whyPopover = nil
        remoteContentPopover = nil
        unsubscribePopover = nil
        translationMenu = nil
        inviteMenu = nil
        messageMenu = nil
    }

    /// Close the signature popover (Esc or a click outside it).
    public func closeSigning() {
        signingPopover = nil
    }
}
