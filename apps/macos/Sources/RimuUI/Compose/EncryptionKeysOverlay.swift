import SwiftUI

/// The open list of keys (`EncryptionKeysPopover`) that a lock asks its
/// window to draw. Drawn beside the lock it would be cut off at the edges of
/// a small window, and in the quick reply at those of the reading pane.
struct EncryptionKeysCard {
    /// The lock's bounds.
    let lock: Anchor<CGRect>
    /// Where the card hangs from the lock.
    let hanging: EncryptionKeysHanging
    /// The card.
    let content: AnyView
}

/// How the list of keys hangs under its lock.
struct EncryptionKeysHanging: Equatable {
    /// The edge of the lock that the card's same edge goes by.
    let edge: HorizontalEdge
    /// How far past that edge the card reaches.
    let outset: CGFloat
    /// The height of the lock's icon, from the lock's top.
    let iconHeight: CGFloat

    /// The distance between the icon and the card.
    static let gap: CGFloat = 8
    /// The least distance between the card and the edges of its area.
    static let margin: CGFloat = 8

    /// The card's place: under the lock, moved sideways as far as needed to
    /// stay in the area, and no higher than the room there. Only when it does
    /// not fit under the lock and there is more room over it, it goes there
    /// (`PopoverPlacement`).
    ///
    /// - Parameters:
    ///   - size: The size the card would like.
    ///   - lock: The lock's frame in the area, from the top left.
    ///   - area: The area's size.
    /// - Returns: The card's frame in the area, from the top left.
    func frame(of size: CGSize, under lock: CGRect, in area: CGSize) -> CGRect {
        let leading: CGFloat
        switch edge {
        case .leading: leading = lock.minX - outset
        case .trailing: leading = lock.maxX + outset - size.width
        }
        // `PopoverPlacement` counts from the bottom, as the screen does.
        let placed: CGRect = PopoverPlacement.place(
            anchor: CGRect(x: leading, y: area.height - lock.minY - iconHeight, width: lock.width, height: iconHeight),
            size: size, within: CGRect(origin: .zero, size: area).insetBy(dx: Self.margin, dy: Self.margin),
            gap: Self.gap, minimumHeight: EncryptionKeysPopover.leastHeight
        ).frame
        return CGRect(x: placed.minX, y: area.height - placed.maxY, width: placed.width, height: placed.height)
    }
}

/// The list of keys that is open in a window, if any.
struct EncryptionKeysCardKey: PreferenceKey {
    /// None is open.
    static var defaultValue: EncryptionKeysCard? { nil }

    /// Keep the first one: a window has one lock.
    ///
    /// - Parameters:
    ///   - value: The card so far.
    ///   - nextValue: The next view's card.
    static func reduce(value: inout EncryptionKeysCard?, nextValue: () -> EncryptionKeysCard?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// Draw the list of keys that a lock inside asks for, above everything
    /// else in this view and within its bounds; not while the lock is
    /// scrolled out of them.
    ///
    /// - Returns: The view with the list.
    func drawsEncryptionKeys() -> some View {
        overlayPreferenceValue(EncryptionKeysCardKey.self) { card in
            GeometryReader { geometry in
                if let card {
                    let lock: CGRect = geometry[card.lock]
                    if CGRect(origin: .zero, size: geometry.size).intersects(lock) {
                        EncryptionKeysLayout(hanging: card.hanging, lock: lock) { card.content }
                    }
                }
            }
        }
    }
}

/// Fills an area and places the list of keys in it.
private struct EncryptionKeysLayout: Layout {
    /// How the card hangs from the lock.
    let hanging: EncryptionKeysHanging
    /// The lock's frame in the area.
    let lock: CGRect

    /// The whole area.
    ///
    /// - Parameters:
    ///   - proposal: The area's size.
    ///   - subviews: The card.
    ///   - cache: Unused.
    /// - Returns: The size.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    /// Place the card (`EncryptionKeysHanging.frame`).
    ///
    /// - Parameters:
    ///   - bounds: The area.
    ///   - proposal: The proposed size.
    ///   - subviews: The card.
    ///   - cache: Unused.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else {
            return
        }
        let frame: CGRect = hanging.frame(of: card.sizeThatFits(.unspecified), under: lock, in: bounds.size)
        card.place(
            at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
}
