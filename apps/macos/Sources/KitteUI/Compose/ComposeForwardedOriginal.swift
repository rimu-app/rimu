import KitteCore
import SwiftUI

/// The compose window's "Forwarded original" card (Figma "Compose, forward
/// with HTML original", light 277:37642, dark 277:37706): at the bottom of
/// the Markdown source pane, under the text. It shows the draft's quoted
/// HTML as the core renders it (`ComposeModel.renderQuoted()`) in a message web view whose `kitte-cid:`
/// images come from the draft's inline images, with the caption and
/// "Remove" (`ComposeModel.removeQuotedOriginal()`) above it. An original
/// taller than `maxHeight` allows scrolls inside the card. Nothing is drawn
/// until the original is rendered; the window asks for the rendering
/// (`ComposeWindow`), because a view that draws nothing runs no task.
struct ComposeForwardedOriginal: View {
    /// The draft.
    let model: ComposeModel
    /// The most height the card may take (the editor keeps the rest).
    let maxHeight: CGFloat
    /// The appearance the window is drawn in (decides the paper card).
    @Environment(\.colorScheme) private var colorScheme: ColorScheme

    /// The card's height without the original: its padding, the caption row and the gap.
    static let chromeHeight: CGFloat = 2 * BodyPaper.verticalPadding + 14 + 10

    /// The most height the card may take in a source pane: the editor
    /// keeps at least half of the space the two share.
    ///
    /// - Parameter paneHeight: The Markdown source pane's height.
    /// - Returns: The card's height limit.
    static func maxHeight(inPane paneHeight: CGFloat) -> CGFloat {
        // Pane padding 20 above and 16 below, the 14 pt header and two 12 pt gaps.
        max(0, (paneHeight - 20 - 14 - 12 - 12 - 16) / 2)
    }

    /// The card, once the original is rendered.
    var body: some View {
        Group {
            if let rendering = model.shownQuotedRendering {
                let style: ForwardedOriginalStyle = ForwardedOriginalStyle.compose(
                    activeSet: ActiveTheme.shared.theme.set(for: colorScheme == .dark ? .dark : .light),
                    needsLightPaper: rendering.rendered.needsLightPaper)
                ForwardedOriginalCard(caption: rendering.caption, style: style, onRemove: { model.removeQuotedOriginal() }) {
                    ScrollingOriginal(
                        document: rendering.rendered.document, onPaper: style.isPaper, loader: imageLoader,
                        maxHeight: max(0, maxHeight - Self.chromeHeight)
                    )
                    // A new document or a switch to or from paper starts a fresh layout.
                    .id(BodyHeightCache.Key(messageID: Self.bodyKey, document: rendering.rendered.document, onPaper: style.isPaper))
                }
            }
        }
    }

    /// The key the original's measured height is cached under (no stored message uses it).
    static let bodyKey: UInt64 = UInt64.max

    /// Serves the original's `kitte-cid:` images from this draft's inline images only.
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
    /// Whether it renders with the light colour scheme (on the paper card).
    let onPaper: Bool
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
                document: document, messageID: ComposeForwardedOriginal.bodyKey, loader: loader, onPaper: onPaper,
                drawsCard: false, onHeight: { contentHeight = $0 })
        }
        .frame(height: min(contentHeight, maxHeight))
    }
}
