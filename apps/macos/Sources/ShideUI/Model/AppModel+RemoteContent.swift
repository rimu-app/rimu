import Foundation

/// The remote content note's links, for the mailbox tab's reader and mail tabs alike.
extension AppModel {
    /// Carry out a link of a message's remote content note in the reader
    /// showing it; a failure shows as a notice.
    ///
    /// - Parameters:
    ///   - action: The link.
    ///   - messageID: The message.
    ///   - reader: The reader showing it (the mailbox tab's or a mail tab's).
    public func remoteContent(_ action: RemoteContentAction, messageID: UInt64, in reader: ReaderModel) async {
        do {
            try await reader.perform(action, on: messageID)
        } catch {
            notice = "\(action.title) failed: \(ErrorText.describe(error))"
        }
    }
}
