import AppKit
import SwiftUI

/// The dashed outline of the place a dragged recipient would drop (Figma
/// 751:109791): radius 8, 1.5 pt, dash 4/3, accent/default.
struct RecipientDropOutline: View {
    /// The outline.
    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// What the pointer carries (Figma 751:110105): the recipient it took; with
/// others an empty one behind it, 6 to the right and below, and their
/// number at the top right corner (accent/default, radius 8, Caption
/// Medium, text/on-accent).
struct RecipientDragPreview<Pill: View>: View {
    /// How many are carried.
    let count: Int
    /// The pills' corner radius.
    let radius: CGFloat
    /// The one in front, drawn as lifted.
    @ViewBuilder let pill: () -> Pill

    /// The pills and the count.
    var body: some View {
        pill()
            .background {
                if count > 1 {
                    Color.clear
                        .recipientGround(isLifted: true, isSelected: false, radius: radius)
                        .offset(x: 6, y: 6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if count > 1 {
                    Text("\(count)")
                        .font(Typography.captionMedium)
                        .foregroundStyle(Palette.textOnAccent)
                        .padding(.horizontal, 5)
                        .frame(minWidth: Metrics.scaled(16), minHeight: Metrics.scaled(16))
                        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .offset(x: 8, y: -8)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Draw a recipient lifted off its field: bg/elevated with a 1 pt
    /// border/strong and the Popover shadow, or on bg/inset in its field.
    ///
    /// - Parameters:
    ///   - isLifted: Whether the pointer carries it.
    ///   - isSelected: Whether it is selected (accent/default).
    ///   - lacksKey: Whether the message cannot be encrypted to it (status/danger-soft).
    ///   - radius: Its corner radius.
    /// - Returns: The view on its ground.
    @ViewBuilder
    func recipientGround(isLifted: Bool, isSelected: Bool, lacksKey: Bool = false, radius: CGFloat) -> some View {
        // A continuous corner of more than half the height leaves notches in a border.
        let shape: RoundedRectangle = RoundedRectangle(cornerRadius: radius, style: isLifted ? .circular : .continuous)
        if isLifted {
            background(Palette.elevated, in: shape)
                .overlay(shape.strokeBorder(Palette.borderStrong, lineWidth: 1))
                .compositingGroup()
                .popoverShadow()
        } else {
            background(isSelected ? Palette.accent : lacksKey ? Palette.dangerSoft : Palette.inset, in: shape)
        }
    }

    /// Let recipients be dragged over this view: draws what the pointer
    /// carries, puts it back on Esc, and selects nothing on a click
    /// anywhere but on a recipient.
    ///
    /// - Parameters:
    ///   - model: The draft.
    ///   - radius: The recipients' corner radius.
    ///   - pill: Draws a recipient lifted.
    /// - Returns: The view.
    func recipientDragging<Pill: View>(
        _ model: ComposeModel, radius: CGFloat, @ViewBuilder pill: @escaping (RecipientChip) -> Pill
    ) -> some View {
        modifier(RecipientDragLayer(model: model, radius: radius, pill: pill))
    }
}

/// The layer `recipientDragging` adds.
private struct RecipientDragLayer<Pill: View>: ViewModifier {
    /// The draft.
    let model: ComposeModel
    /// The recipients' corner radius.
    let radius: CGFloat
    /// Draws a recipient lifted.
    @ViewBuilder let pill: (RecipientChip) -> Pill
    /// Esc while recipients are dragged.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Clicks that end the selection.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()

    /// The fields with what the pointer carries over them.
    ///
    /// - Parameter content: The fields.
    /// - Returns: The view.
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    if let drag = model.recipientDrag, let first = drag.chips.first {
                        let origin: CGPoint = proxy.frame(in: .global).origin
                        RecipientDragPreview(count: drag.chips.count, radius: radius) { pill(first) }
                            .fixedSize()
                            .offset(
                                x: drag.point.x - drag.grab.width - origin.x,
                                y: drag.point.y - drag.grab.height - origin.y)
                    }
                }
                .allowsHitTesting(false)
            }
            .background(WindowReader { window in
                keys.window = window
                clicks.window = window
            })
            .onAppear {
                clicks.ignores = RecipientMouseView.isHit(by:)
                clicks.start { [model] in model.clearRecipientSelection() }
            }
            .onChange(of: model.currentSelection) { TextMenuPanel.shared.closeIfOutdated() }
            .onChange(of: model.recipientDrag != nil) { _, isDragging in
                if isDragging {
                    keys.start { [model] key in
                        switch key {
                        case .close: model.cancelRecipientDrag()
                        // The pointer has the recipients: these keys do nothing meanwhile.
                        case .up, .down, .run: break
                        }
                        return true
                    }
                } else {
                    keys.stop()
                }
            }
            .onDisappear {
                keys.stop()
                clicks.stop()
                model.cancelRecipientDrag()
            }
    }
}
