import RimuCore
import SwiftUI

/// The compose window's "Forwarded original" card (Figma "Compose, forward
/// with HTML original", light 277:37642, dark 277:37706): at the bottom of
/// the Markdown source pane, under the text. It shows the draft's quoted
/// HTML as the core renders it (`ComposeModel.renderQuoted()`) in a message web view whose `rimu-cid:`
/// images come from the draft's inline images, with the caption and
/// "Remove" (`ComposeModel.removeQuotedOriginal()`; for one that was
/// encrypted `removeEncryptedOriginal()`) above it. An original
/// taller than `maxHeight` allows scrolls inside the card. Nothing is drawn
/// until the original is rendered; the window asks for the rendering
/// (`ComposeWindow`), because a view that draws nothing runs no task.
struct ComposeForwardedOriginal: View {
    /// The draft.
    let model: ComposeModel
    /// Whether a light-only original is darkened in a dark colour set (the Appearance setting).
    var darkensLightEmails: Bool = true
    /// The most height the card may take (the editor keeps the rest).
    let maxHeight: CGFloat
    /// Closes the card to a line (Zen); `nil` for a card that is always open.
    var onClose: (@MainActor () -> Void)?
    /// The appearance the window is drawn in (decides darkening and the paper card).
    @Environment(\.colorScheme) private var colorScheme: ColorScheme

    /// The card's height without the original: its padding, the caption row and the gap.
    static var chromeHeight: CGFloat { 2 * BodyPaper.verticalPadding + Metrics.scaled(14) + 10 }

    /// The most height the card may take in a source pane: the editor
    /// keeps at least half of the space the two share.
    ///
    /// - Parameters:
    ///   - paneHeight: The Markdown source pane's height.
    ///   - signatureHeight: The height of the signature shown under the card
    ///     (`ComposeSignatureText.height(of:)`); 0 when none shows.
    /// - Returns: The card's height limit.
    static func maxHeight(inPane paneHeight: CGFloat, signatureHeight: CGFloat = 0) -> CGFloat {
        // Pane padding 20 above and 16 below, the 14 pt header and two 12 pt
        // gaps; a signature under the card takes its height after another 12 pt gap.
        let signature: CGFloat = signatureHeight > 0 ? signatureHeight + 12 : 0
        return max(0, (paneHeight - 20 - Metrics.scaled(14) - 12 - 12 - 16 - signature) / 2)
    }

    /// The card, once the original is rendered.
    var body: some View {
        Group {
            if let rendering = model.shownQuotedRendering {
                let treatment: BodyTreatment = BodyPaper.treatment(
                    activeSet: ActiveTheme.shared.theme.set(for: colorScheme == .dark ? .dark : .light),
                    needsLightPaper: rendering.rendered.needsLightPaper,
                    darkening: BodyPaper.darkening(setting: darkensLightEmails))
                ForwardedOriginalCard(
                    caption: model.quotedCaption ?? rendering.caption, style: ForwardedOriginalStyle.compose(treatment: treatment),
                    onRemove: { remove() }, onClose: onClose
                ) {
                    ScrollingOriginal(
                        document: rendering.rendered.document, treatment: treatment, loader: imageLoader,
                        maxHeight: max(0, maxHeight - Self.chromeHeight)
                    )
                    // A new document or another treatment (paper, darkened) starts a fresh layout.
                    .id(BodyHeightCache.Key(messageID: Self.bodyKey, document: rendering.rendered.document, treatment: treatment))
                }
            }
        }
    }

    /// Take the original out of the draft.
    private func remove() {
        if model.sendsEncryptedOriginal {
            Task { await model.removeEncryptedOriginal() }
        } else {
            model.removeQuotedOriginal()
        }
    }

    /// The key the original's measured height is cached under (no stored message uses it).
    static let bodyKey: UInt64 = UInt64.max

    /// Serves the original's `rimu-cid:` images from this draft's inline images only.
    private var imageLoader: CIDSchemeHandler.Loader {
        let model: ComposeModel = self.model
        return { _, cid in
            await MainActor.run { model.inlineImage(cid: cid) }
        }
    }
}

/// A rendered original that takes its content's height up to a limit and
/// scrolls inside it beyond that.
private struct ScrollingOriginal: View {
    /// The safe HTML document.
    let document: String
    /// How it is shown (darkened, on the paper card, or as it is).
    let treatment: BodyTreatment
    /// Loads inline images.
    let loader: CIDSchemeHandler.Loader
    /// The most height it may take.
    let maxHeight: CGFloat
    /// The document's height, once known.
    @State private var contentHeight: CGFloat = BodyLayout.placeholderHeight

    /// The fitted web view in a scroll view no taller than the limit.
    var body: some View {
        ScrollView(.vertical) {
            FittedMessageBody(
                document: document, messageID: ComposeForwardedOriginal.bodyKey, loader: loader,
                treatment: treatment, drawsCard: false, onHeight: { contentHeight = $0 })
        }
        .frame(height: min(contentHeight, maxHeight))
    }
}
