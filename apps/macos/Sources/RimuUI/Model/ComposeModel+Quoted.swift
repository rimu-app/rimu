import Foundation
import RimuCore

/// A draft's quoted original as rendered for display.
public struct QuotedRendering: Equatable, Sendable {
    /// The quoted HTML it was rendered from (`QuotedOriginal.html`).
    public var html: String
    /// The core's rendering: the document, whether it needs the light paper
    /// card, whether it is the original of a forward or of a reply, and the
    /// original message's sender and date.
    public var rendered: QuotedDocument

    /// Create a rendering.
    ///
    /// - Parameters:
    ///   - html: The quoted HTML.
    ///   - rendered: The core's rendering of it.
    public init(html: String, rendered: QuotedDocument) {
        self.html = html
        self.rendered = rendered
    }

    /// The card's caption: "Forwarded message · <sender> · <date>", or
    /// "Original message · <sender> · <date>" in a reply.
    public var caption: String {
        ForwardedCaption.text(kind: rendered.kind, sender: rendered.sender, date: rendered.date)
    }
}

/// The original's card of the compose window (a forward's "Forwarded
/// original", a reply's "Original message"): the draft's quoted HTML
/// rendered by the core (`MailService.renderQuoted`). The card asks for
/// a rendering whenever the quoted HTML changes; "Remove" is
/// `removeQuotedOriginal()`, or `removeEncryptedOriginal()` when the
/// original was encrypted.
extension ComposeModel {
    /// The rendering to show: the last one, while it still belongs to the
    /// draft's quoted HTML; `nil` without a quoted original or before it is rendered.
    public var shownQuotedRendering: QuotedRendering? {
        guard let html = draft.quoted?.html, let rendering = quotedRendering, rendering.html == html else {
            return nil
        }
        return rendering
    }

    /// The card's caption (`QuotedRendering.caption`), which ends with "not
    /// encrypted" for an original that was encrypted and would go out unencrypted; `nil` before it is rendered.
    public var quotedCaption: String? {
        shownQuotedRendering.map { rendering in
            exposesEncryptedOriginal ? "\(rendering.caption) · \(EncryptedOriginalText.notEncrypted)" : rendering.caption
        }
    }

    /// Render the draft's quoted HTML off the main thread and keep the
    /// result; without a quoted original the rendering is cleared. A result
    /// that arrives after the quoted HTML changed or was removed is dropped.
    /// The core is told the message the original belongs to (the one
    /// forwarded, else the one answered), whose sender decides about remote content.
    public func renderQuoted() async {
        guard let html = draft.quoted?.html else {
            quotedRendering = nil
            return
        }
        guard quotedRendering?.html != html else {
            return
        }
        let service: MailService = mailService
        let original: UInt64? = forwardOf ?? draft.forwardOf ?? draft.inReplyTo
        let rendered: QuotedDocument? = try? await Background.run { try service.renderQuoted(html: html, forwardOf: original) }
        guard let rendered, draft.quoted?.html == html else {
            return
        }
        quotedRendering = QuotedRendering(html: html, rendered: rendered)
    }
}
