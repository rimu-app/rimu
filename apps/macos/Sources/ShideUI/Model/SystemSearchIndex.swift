import Foundation
import ShideCore

/// The operating system's search index as the app uses it (Spotlight on
/// macOS), behind a protocol so tests never touch the real one.
///
/// The index keeps a client state next to its entries: the token of the
/// store it was fed from. Every call may take a while and runs off the main
/// actor.
public protocol SystemSearchIndex: Sendable {
    /// The token stored with the entries.
    ///
    /// - Returns: The token, or `nil` for an index that was never fed or was lost.
    /// - Throws: The system's error.
    func clientState() async throws -> String?

    /// Add or replace messages and store the token with them.
    ///
    /// - Parameters:
    ///   - messages: The messages.
    ///   - clientState: The token of the store they come from.
    /// - Throws: The system's error; nothing may be assumed written then.
    func index(_ messages: [SystemSearchMessage], clientState: String) async throws

    /// Remove messages; unknown ids are ignored.
    ///
    /// - Parameter messageIDs: The messages.
    /// - Throws: The system's error.
    func remove(messageIDs: [UInt64]) async throws

    /// Remove every entry the app ever wrote.
    ///
    /// - Throws: The system's error.
    func removeAll() async throws
}

/// How a message is named in the system's index.
public enum SystemSearchIdentifier {
    /// The prefix of every identifier.
    static let prefix: String = "message/"

    /// The identifier of a message.
    ///
    /// - Parameter messageID: The message id.
    /// - Returns: `message/<id>`.
    public static func make(messageID: UInt64) -> String {
        "\(prefix)\(messageID)"
    }

    /// The message an identifier names.
    ///
    /// - Parameter identifier: An identifier the system handed back (a picked result).
    /// - Returns: The message id, or `nil` for anything `make` did not write.
    public static func messageID(from identifier: String) -> UInt64? {
        guard identifier.hasPrefix(prefix) else {
            return nil
        }
        return UInt64(identifier.dropFirst(prefix.count))
    }
}
