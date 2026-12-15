import Foundation
import RimuCore

/// What the UI asks of the mail core about a message as it was delivered,
/// and about messages opened from a file.
public protocol MessageSourceService: AnyObject, Sendable {
    /// A message exactly as it was delivered.
    ///
    /// - Parameter messageId: The message (a stored one, or one opened from a file).
    /// - Returns: Its bytes, unchanged.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func rawMessage(messageId: UInt64) throws -> Data

    /// Every header of a message, in the order they stand in it, each value
    /// unfolded and decoded.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The headers; duplicates such as `Received` are kept.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func messageHeaders(messageId: UInt64) throws -> [SourceHeader]

    /// Read a message from a file's bytes, for showing only: nothing is
    /// added to the store or to any account. The core keeps the bytes in
    /// memory until the app quits, so the message can be rendered, answered
    /// and saved by its id like a stored one.
    ///
    /// - Parameter bytes: The file's content.
    /// - Returns: A row for the message, with no mailbox.
    /// - Throws: `RimuError` when the bytes are not a readable message.
    func openMessageFile(bytes: Data) throws -> MessageRow
}
