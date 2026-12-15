import Foundation
import RimuCore

/// A message's source and messages opened from a file: each call forwards
/// to the method of the same name on `Rimu`.
extension RimuMailService {
    /// Forwards to `Rimu.rawMessage(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: Its bytes as delivered.
    public func rawMessage(messageId: UInt64) throws -> Data {
        try core.rawMessage(messageId: messageId)
    }

    /// Forwards to `Rimu.messageHeaders(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: Its headers in order.
    public func messageHeaders(messageId: UInt64) throws -> [SourceHeader] {
        try core.messageHeaders(messageId: messageId).map { SourceHeader(name: $0.name, value: $0.value) }
    }

    /// Forwards to `Rimu.openMessageFile(bytes:)`.
    ///
    /// - Parameter bytes: The file's content.
    /// - Returns: A row for the message.
    public func openMessageFile(bytes: Data) throws -> MessageRow {
        try core.openMessageFile(bytes: bytes)
    }
}
