import Foundation

/// What a key press resolves to in the main window.
public enum KeyResolution: Equatable, Sendable {
    /// A command to run.
    case command(MailCommand)
    /// The first key of a sequence: wait for the next one (the press is taken).
    case pending
    /// Not a shortcut: let the press through.
    case passThrough
}

/// Single-key shortcuts plus the two-key "Go to Inbox" sequence: `g`, then
/// `i` within a second. Any other key after `g` cancels the sequence and is
/// handled as usual; so is an `i` that comes too late.
public struct KeySequence: Equatable, Sendable {
    /// How long the second key may take.
    public static let timeout: TimeInterval = 1

    /// When `g` was pressed, while waiting for the second key.
    private var pendingSince: Date?

    /// Start with no sequence pending.
    public init() {}

    /// Resolve a key press.
    ///
    /// - Parameters:
    ///   - characters: The characters the key produced (with Shift applied).
    ///   - hasCommandLikeModifier: Whether Command, Control or Option was held.
    ///   - now: When the key was pressed.
    /// - Returns: The command, `.pending` after `g`, or `.passThrough`.
    public mutating func resolve(characters: String, hasCommandLikeModifier: Bool, now: Date) -> KeyResolution {
        let started: Date? = pendingSince
        pendingSince = nil
        guard !hasCommandLikeModifier else {
            return .passThrough
        }
        if let started, now.timeIntervalSince(started) <= Self.timeout, characters == "i" {
            return .command(.goToInbox)
        }
        if characters == "g" {
            pendingSince = now
            return .pending
        }
        return KeyboardMap.command(characters: characters, hasCommandLikeModifier: false).map(KeyResolution.command) ?? .passThrough
    }
}
