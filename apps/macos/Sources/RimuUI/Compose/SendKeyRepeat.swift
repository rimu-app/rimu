import Foundation

extension ComposeKey {
    /// Whether a key press is the automatic repeat of a held Send key. Such
    /// a repeat is swallowed and does nothing: holding `⌘Return` must not
    /// count as the second press that sends past the missing attachment
    /// warning ("Send Anyway"), nor queue anything twice.
    ///
    /// - Parameters:
    ///   - key: The compose key.
    ///   - isARepeat: Whether the event is a key repeat (`NSEvent.isARepeat`).
    /// - Returns: `true` for a repeated Send.
    static func isRepeatedSend(_ key: ComposeKey, isARepeat: Bool) -> Bool {
        key == .send && isARepeat
    }
}
