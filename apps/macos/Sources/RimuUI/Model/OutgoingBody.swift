import Foundation
import RimuCore

/// What the Outbox reading pane draws for a waiting message's body (Figma
/// "Outbox, forward with HTML original — Dark"): the user's own text
/// straight on the pane, and under it the forwarded HTML original with its
/// caption ("Forwarded message · <sender> · <date>"; a reply's original is
/// captioned "Original message · <sender> · <date>"). When the active colour
/// set is a dark one and the core marks the original light-only, the
/// original is darkened, or with darkening off caption and original sit on
/// the paper card (`BodyPaper`). A message without a
/// quoted original is its one document, as before.
public struct OutgoingBody: Equatable, Sendable {
    /// The user's own text as a document; `nil` when the message has a
    /// quoted original and the text is empty (nothing is drawn for it).
    public let note: String?
    /// The forwarded or answered original as a document; `nil` when the message has none.
    public let quoted: String?
    /// How the original is shown (`BodyPaper.treatment`).
    public let quotedTreatment: BodyTreatment
    /// Whether the original sits on the light paper card.
    public var quotedOnPaper: Bool {
        switch quotedTreatment {
        case .paper:
            return true
        case .asIs, .darkened:
            return false
        }
    }
    /// The caption above the original: "Forwarded message · <sender> · <date>",
    /// or "Original message · <sender> · <date>" in a reply.
    public let caption: String

    /// Decide what to draw for a waiting message.
    ///
    /// - Parameters:
    ///   - message: The message as it will be sent.
    ///   - activeSet: The colour set the pane is drawn with.
    ///   - darkening: Whether a light-only original is darkened rather than
    ///     put on the paper card (the Appearance setting).
    public init(message: OutgoingMessage, activeSet: ColorSet, darkening: Bool) {
        guard let quoted = message.quotedDocument else {
            note = message.document
            self.quoted = nil
            quotedTreatment = .asIs
            caption = ""
            return
        }
        note = Self.isEmpty(document: message.document) ? nil : message.document
        self.quoted = quoted
        quotedTreatment = BodyPaper.treatment(
            activeSet: activeSet, needsLightPaper: message.quotedNeedsLightPaper, darkening: darkening)
        // A message stored before the kind was reported is a forward: only forwards carried an original.
        caption = ForwardedCaption.text(
            kind: message.quotedKind ?? .forwarded, sender: message.quotedSender, date: message.quotedDate)
    }

    /// Whether an HTML document shows nothing: outside its head, styles and
    /// scripts it has no text but whitespace and no image, rule or other
    /// drawn element.
    ///
    /// - Parameter document: A complete HTML document.
    /// - Returns: `true` when drawing it would leave a blank gap.
    public static func isEmpty(document: String) -> Bool {
        var text: String = document
        for pattern in [#"(?is)<head\b.*?</head\s*>"#, #"(?is)<style\b.*?</style\s*>"#, #"(?is)<script\b.*?</script\s*>"#, #"(?s)<!--.*?-->"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        if text.range(of: #"(?i)<(img|hr|svg|video|audio|table|input|button|picture)\b"#, options: .regularExpression) != nil {
            return false
        }
        text = text.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)&(nbsp|#160|#xa0);"#, with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
