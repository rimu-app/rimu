import Foundation
import Observation
import RimuCore

/// How the lock after the From address looks.
public enum EncryptionLock: Equatable, Sendable {
    /// Open: the message goes out unencrypted.
    case open
    /// Closed: it goes out encrypted.
    case closed
    /// Closed, and the message cannot be sent like this.
    case blocked
}

/// What the line in the bottom row says about an encrypted message.
public enum EncryptionLine: Equatable, Sendable {
    /// Somebody has no usable key. A PGP key can be added from a file for
    /// `address`; `nil` where that is no help.
    case problem(text: String, address: String?)
    /// Somebody has another key than before; the message can be sent.
    case newKey(text: String)

    /// The text.
    public var text: String {
        switch self {
        case .problem(let text, _), .newKey(let text): return text
        }
    }
}

/// What a draft knows about encrypting it: the core's answer about
/// everyone's keys, and whether a Send was held back.
@MainActor
@Observable
public final class ComposeEncryption {
    /// The core's last answer; `nil` before the first one and when the
    /// sending address has no key of its own.
    public internal(set) var check: EncryptionCheck?
    /// Whether a Send was held back and what held it back is still there.
    public private(set) var isHeld: Bool = false
    /// Whether that is shown on the line itself (a red background) instead of
    /// by motion, because Reduce Motion was on.
    public private(set) var highlightsLine: Bool = false
    /// Counts the Sends held back with motion: the compose window shakes and
    /// the quick reply glows when it changes.
    public private(set) var effects: Int = 0
    /// Whether a Send is being checked; another one does nothing meanwhile.
    @ObservationIgnored var isChecking: Bool = false
    /// The running question to the core; exposed so tests can await it.
    @ObservationIgnored public internal(set) var task: Task<Void, Never>?
    /// Whether Reduce Motion is on, read when a Send is held back.
    @ObservationIgnored var reducesMotion: @MainActor () -> Bool = {
        AttachmentWarningSnapshotSample.reducesMotion ?? Motion.systemReduces
    }
    /// Speaks a line to VoiceOver.
    @ObservationIgnored var announce: @MainActor (String) -> Void = { Announcer.say($0) }

    /// Create the state of a draft.
    public init() {}

    /// Whether the line has its red background: held back with Reduce Motion on.
    public var showsHighlight: Bool {
        isHeld && highlightsLine
    }

    /// Hold a Send back.
    ///
    /// - Parameter text: The line that says why.
    func hold(_ text: String) {
        isHeld = true
        highlightsLine = reducesMotion()
        if !highlightsLine {
            effects += 1
        }
        announce(text)
    }

    /// What held a Send back is gone.
    func release() {
        if isHeld {
            isHeld = false
            highlightsLine = false
        }
    }
}
