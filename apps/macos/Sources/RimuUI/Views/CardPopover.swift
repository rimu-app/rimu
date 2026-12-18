import SwiftUI

/// A popover that a view inside the message card asks the card to draw.
///
/// A popover drawn by its own mark sits inside the card's rows, so the
/// card's border line runs over it and the reply bar under the card covers
/// it when the message is short. The card draws these above its border
/// instead (`ReadingPaneView.pane`).
struct CardPopover {
    /// The bounds of the view the popover hangs from.
    let anchor: Anchor<CGRect>
    /// Where the popover's top leading corner is, from the anchor's.
    let offset: CGSize
    /// The popover.
    let content: AnyView
}

/// The popovers the views inside a message card ask it to draw.
struct CardPopoverKey: PreferenceKey {
    /// No popover.
    static var defaultValue: [CardPopover] { [] }

    /// Collect the popovers of all views.
    ///
    /// - Parameters:
    ///   - value: The popovers so far.
    ///   - nextValue: The next view's popovers.
    static func reduce(value: inout [CardPopover], nextValue: () -> [CardPopover]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// Ask the message card to draw a popover hanging from this view.
    ///
    /// - Parameters:
    ///   - isOpen: Whether the popover is shown.
    ///   - offset: Where its top leading corner is, from this view's.
    ///   - content: The popover.
    /// - Returns: The view, reporting the popover to the card while open.
    func cardPopover<Content: View>(
        isOpen: Bool, offset: CGSize, @ViewBuilder content: () -> Content
    ) -> some View {
        let popover: AnyView? = isOpen ? AnyView(content()) : nil
        return anchorPreference(key: CardPopoverKey.self, value: .bounds) { anchor in
            popover.map { [CardPopover(anchor: anchor, offset: offset, content: $0)] } ?? []
        }
    }

    /// Draw the popovers the views inside ask for, above everything else
    /// this view draws.
    ///
    /// - Returns: The view with its popovers.
    func drawsCardPopovers() -> some View {
        overlayPreferenceValue(CardPopoverKey.self) { popovers in
            GeometryReader { geometry in
                ForEach(Array(popovers.enumerated()), id: \.offset) { _, popover in
                    PlacedCardPopover(
                        popover: popover, anchor: geometry[popover.anchor], cardWidth: geometry.size.width)
                }
            }
        }
    }
}

/// One popover where the card draws it: hanging from its anchor, and moved
/// left as far as needed to end at the card's trailing edge, so a mark far
/// to the right in a narrow pane does not push it out of the window.
private struct PlacedCardPopover: View {
    /// The popover.
    let popover: CardPopover
    /// The anchor's frame in the card.
    let anchor: CGRect
    /// The card's width.
    let cardWidth: CGFloat

    /// The popover's own width, once laid out.
    @State private var width: CGFloat = 0

    /// The popover at its place.
    var body: some View {
        popover.content
            .fixedSize()
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .offset(
                x: CardPopoverPlace.leading(
                    wanted: anchor.minX + popover.offset.width, width: width, cardWidth: cardWidth),
                y: anchor.minY + popover.offset.height)
    }
}

/// Where a card's popover goes.
enum CardPopoverPlace {
    /// The popover's leading edge in the card.
    ///
    /// - Parameters:
    ///   - wanted: Where it hangs from its anchor.
    ///   - width: The popover's width.
    ///   - cardWidth: The card's width.
    /// - Returns: `wanted`, or less so that the popover ends at the card's
    ///   trailing edge; never left of the card's leading edge.
    static func leading(wanted: CGFloat, width: CGFloat, cardWidth: CGFloat) -> CGFloat {
        max(0, min(wanted, cardWidth - width))
    }
}
