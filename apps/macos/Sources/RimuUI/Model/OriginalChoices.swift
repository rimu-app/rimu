import Observation

/// The messages whose original the user asked to see instead of the
/// darkened version ("Show Original" in a message's actions). A choice is
/// per message, shared by every view of that message (the reading pane, mail
/// tabs, message windows) and lasts while the app runs; nothing is stored.
@MainActor
@Observable
public final class OriginalChoices {
    /// The messages shown as their original.
    public private(set) var messageIDs: Set<UInt64> = []

    /// Create the choices, with every message darkened.
    public init() {}

    /// Whether a message's original is shown.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: `true` after "Show Original", until "Show Darkened".
    public func showsOriginal(_ messageID: UInt64) -> Bool {
        messageIDs.contains(messageID)
    }

    /// Switch a message between its original and the darkened version.
    ///
    /// - Parameter messageID: The message.
    public func toggle(_ messageID: UInt64) {
        if messageIDs.remove(messageID) == nil {
            messageIDs.insert(messageID)
        }
    }
}
