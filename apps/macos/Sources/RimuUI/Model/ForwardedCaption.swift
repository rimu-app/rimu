import Foundation
import RimuCore

/// The caption at the top of a "Forwarded original" card (Figma 277:37646,
/// 173:22852): "Forwarded message · <sender> · <date>", for example
/// "Forwarded message · Northside Roasters · Nov 30, 07:30". The card of a
/// reply's original (Figma "Compose, reply with original") leads with
/// "Original message". A part that is not known is left out together with
/// its separator.
public enum ForwardedCaption {
    /// The first part of a forward's caption.
    public static let lead: String = "Forwarded message"
    /// The first part of a reply's caption.
    public static let replyLead: String = "Original message"
    /// The "Remove" link's title in the compose window's card.
    public static let removeTitle: String = "Remove"

    /// The first part of the caption for a kind of original.
    ///
    /// - Parameter kind: Whether the original is a forward's or a reply's.
    /// - Returns: "Forwarded message" or "Original message".
    public static func lead(of kind: QuotedKind) -> String {
        switch kind {
        case .forwarded:
            return lead
        case .replied:
            return replyLead
        }
    }

    /// The caption for a quoted original.
    ///
    /// - Parameters:
    ///   - kind: Whether the original is a forward's or a reply's.
    ///   - sender: The sender's display name or address; empty when unknown.
    ///   - date: The message's date as Unix seconds; `nil` when unknown.
    /// - Returns: The caption.
    public static func text(kind: QuotedKind, sender: String, date: Int64?) -> String {
        let name: String = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return [lead(of: kind), name, MessageFormatting.dayAndTime(date)].filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

/// How a "Forwarded original" card is drawn.
public enum ForwardedOriginalStyle: Equatable, Sendable, CaseIterable {
    /// The light paper card (`BodyPaperCard`): the active colour set is a
    /// dark one, the original is light-only and darkening is off. Its
    /// caption, link and content use the light colours.
    case paper
    /// A bg/surface card with a 1 pt inside border/subtle stroke (the
    /// compose window's card off paper).
    case bordered
    /// No card: the caption and the original straight on the pane (the
    /// Outbox off paper).
    case plain

    /// The compose window's card style.
    ///
    /// - Parameters:
    ///   - activeSet: The colour set the window is drawn with.
    ///   - needsLightPaper: The core's verdict that the original is light-only.
    ///   - darkening: Whether a light-only original is darkened rather than
    ///     put on the paper card.
    /// - Returns: `.paper` for an original shown on paper, else `.bordered`.
    public static func compose(activeSet: ColorSet, needsLightPaper: Bool, darkening: Bool) -> ForwardedOriginalStyle {
        compose(
            treatment: BodyPaper.treatment(activeSet: activeSet, needsLightPaper: needsLightPaper, darkening: darkening))
    }

    /// The compose window's card style for an original shown with a treatment.
    ///
    /// - Parameter treatment: How the original is shown (`BodyPaper.treatment`).
    /// - Returns: `.paper` on paper; `.bordered` for a darkened original
    ///   and one shown as it is.
    public static func compose(treatment: BodyTreatment) -> ForwardedOriginalStyle {
        switch treatment {
        case .paper:
            return .paper
        case .asIs, .darkened:
            return .bordered
        }
    }

    /// The Outbox pane's style.
    ///
    /// - Parameter onPaper: Whether the original sits on the paper card (`OutgoingBody.quotedOnPaper`).
    /// - Returns: `.paper` or `.plain`.
    public static func outbox(onPaper: Bool) -> ForwardedOriginalStyle {
        onPaper ? .paper : .plain
    }

    /// Whether the original renders with the light colour scheme.
    public var isPaper: Bool {
        switch self {
        case .paper:
            return true
        case .bordered, .plain:
            return false
        }
    }
}
