import Observation
import RimuCore

/// Which messages are shown simplified (the sender's text, links and
/// pictures in the user's font and colours, without the sender's layout).
/// Settings › Reading › "Simplify emails" gives the default for every
/// message; a message's own "Simplify" / "Show Original" button switches
/// that message only, whatever the setting is. A choice is per message,
/// shared by every view of that message (the reading pane, mail tabs,
/// message windows) and lasts while the app runs; nothing is stored. Modelled
/// on `OriginalChoices`.
@MainActor
@Observable
public final class SimplifiedChoices {
    /// The per-message button's title while the mail is shown as sent.
    public static let simplifyTitle: String = "Simplify"
    /// The per-message button's title while the mail is shown simplified.
    public static let showOriginalTitle: String = "Show Original"

    /// The messages whose own choice differs from asking the setting: `true`
    /// for simplified, `false` for as sent.
    public private(set) var choices: [UInt64: Bool] = [:]

    /// The setting "Simplify emails", read each time it is needed.
    @ObservationIgnored private let simplifiesByDefault: @MainActor () -> Bool

    /// Create the choices, with every message following the setting.
    ///
    /// - Parameter simplifiesByDefault: Reads `ReadingSettings.simplifiesEmails`.
    public init(simplifiesByDefault: @escaping @MainActor () -> Bool = { false }) {
        self.simplifiesByDefault = simplifiesByDefault
    }

    /// Whether a message is shown simplified.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: The message's own choice, else the setting.
    public func isSimplified(_ messageID: UInt64) -> Bool {
        choices[messageID] ?? simplifiesByDefault()
    }

    /// Switch a message between simplified and as sent.
    ///
    /// - Parameter messageID: The message.
    public func toggle(_ messageID: UInt64) {
        choices[messageID] = !isSimplified(messageID)
    }

    /// Whether a message's "Simplify" button is offered, and its state.
    ///
    /// - Parameters:
    ///   - body: The loaded body, or `nil` while there is none.
    ///   - wantsSimplified: What `isSimplified` says for the message.
    /// - Returns: `nil` (no button) without a loaded body and for plain-text
    ///   mail, which has no layout to drop; else `wantsSimplified`, so the
    ///   button follows the choice at once and the document follows when it
    ///   has been rendered again.
    public static func buttonState(body: RenderedBody?, wantsSimplified: Bool) -> Bool? {
        guard let body, body.isHtml else {
            return nil
        }
        return wantsSimplified
    }

    /// Whether a loaded document is not the one the choice asks for.
    ///
    /// - Parameters:
    ///   - body: The loaded body, or `nil` while there is none.
    ///   - wantsSimplified: What `isSimplified` says for the message.
    /// - Returns: `true` for HTML mail whose document is simplified when it
    ///   should be as sent, or the other way round: it must be rendered again.
    public static func needsOtherLayout(body: RenderedBody?, wantsSimplified: Bool) -> Bool {
        guard let body, body.isHtml else {
            return false
        }
        return body.simplified != wantsSimplified
    }

    /// The per-message button's tooltip: what a click does. Its name stays, as it shows whether it is on.
    ///
    /// - Parameter isSimplified: Whether the message is shown simplified.
    /// - Returns: "Show Original" for a simplified message, else "Simplify".
    public static func toggleTitle(isSimplified: Bool) -> String {
        isSimplified ? showOriginalTitle : simplifyTitle
    }
}
