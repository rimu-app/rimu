import Foundation
import KitteCore

/// A draft's quoted original as rendered for display.
public struct QuotedRendering: Equatable, Sendable {
    /// The quoted HTML it was rendered from (`QuotedOriginal.html`).
    public var html: String
    /// The core's rendering: the document, whether it needs the light paper
    /// card, and the forwarded message's sender and date.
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

    /// The card's caption: "Forwarded message · <sender> · <date>".
    public var caption: String {
        ForwardedCaption.text(sender: rendered.sender, date: rendered.date)
    }
}

/// The "Forwarded original" card of the compose window: the draft's quoted
/// HTML rendered by the core (`MailService.renderQuoted`). The card asks for
/// a rendering whenever the quoted HTML changes; "Remove" is
/// `removeQuotedOriginal()`.
extension ComposeModel {
    /// The rendering to show: the last one, while it still belongs to the
    /// draft's quoted HTML; `nil` without a quoted original or before it is rendered.
    public var shownQuotedRendering: QuotedRendering? {
        guard let html = draft.quoted?.html, let rendering = quotedRendering, rendering.html == html else {
            return nil
        }
        return rendering
    }

    /// Render the draft's quoted HTML off the main thread and keep the
    /// result; without a quoted original the rendering is cleared. A result
    /// that arrives after the quoted HTML changed or was removed is dropped.
    public func renderQuoted() async {
        guard let html = draft.quoted?.html else {
            quotedRendering = nil
            return
        }
        guard quotedRendering?.html != html else {
            return
        }
        let service: MailService = mailService
        let forwarded: UInt64? = forwardOf ?? draft.forwardOf
        let rendered: QuotedDocument? = try? await Background.run { try service.renderQuoted(html: html, forwardOf: forwarded) }
        guard let rendered, draft.quoted?.html == html else {
            return
        }
        quotedRendering = QuotedRendering(html: html, rendered: rendered)
    }
}
