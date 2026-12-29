import Foundation
import RimuCore

/// The encryption popover of an encrypted message that was opened (Figma
/// "46 · Encrypted mail", "Reading view, encryption details"): what opened
/// it. Open for one message at a time; Esc, a click away, another
/// conversation or an empty reader close it, and so does opening any other
/// popover of the reader.
extension ReaderModel {
    /// Open a message's encryption popover, or close it when it is the one
    /// open (a click on the lock after the sender's address). Opening
    /// another message's closes the first; any other popover of the reader
    /// closes.
    ///
    /// - Parameter messageID: The message whose lock was clicked.
    public func toggleEncryption(for messageID: UInt64) {
        encryptionPopover = encryptionPopover == messageID ? nil : messageID
        signingPopover = nil
        trackersPopover = nil
        whyPopover = nil
        remoteContentPopover = nil
        unsubscribePopover = nil
        translationMenu = nil
        inviteMenu = nil
        messageMenu = nil
    }

    /// The subject from inside the open message's encryption, when it
    /// differs from the list row's (see `EncryptionNote.subjectInside`).
    public var subjectInsideEncryption: String? {
        guard let row = state.row, let details = state.messages.first(where: { $0.id == row.id })?.details else {
            return nil
        }
        return EncryptionNote.subjectInside(status: details.encryption, inside: details.subject, listed: row.subject)
    }

    /// Close the encryption popover (Esc or a click outside it).
    public func closeEncryption() {
        encryptionPopover = nil
    }
}
