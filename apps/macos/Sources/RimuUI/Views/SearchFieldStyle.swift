import SwiftUI

/// The look of the Figma "Search" field (component 5:78) in its two states.
///
/// Idle: bg/inset, no outline, a "/" keycap. Focused: bg/surface, a 2 pt
/// inside stroke of accent/default, a 3 pt solid ring of accent/default at
/// 30 % outside the field (radius 8 + 3), and an "esc" keycap.
struct SearchFieldStyle: Equatable {
    /// An outline drawn inside the field's edge.
    struct Stroke: Equatable {
        /// The line colour.
        let color: Color
        /// The line width in points.
        let width: CGFloat
    }

    /// A solid ring drawn outside the field's edge (Figma: a spread shadow).
    struct Ring: Equatable {
        /// The ring colour.
        let color: Color
        /// The ring width in points.
        let width: CGFloat
    }

    /// The field's corner radius.
    static let cornerRadius: CGFloat = 8
    /// The ring's corner radius: the field's plus the ring width.
    static let ringCornerRadius: CGFloat = 11

    /// The fill.
    let fill: Color
    /// The inside stroke, if any.
    let stroke: Stroke?
    /// The outside ring, if any.
    let ring: Ring?
    /// The keycap text shown while the query is empty or the field is focused.
    let keycap: String

    /// The look for a focus state.
    ///
    /// - Parameters:
    ///   - isFocused: Whether the field has the keyboard.
    ///   - preset: The shortcut preset whose Search key the idle field shows (Gmail unless given).
    init(isFocused: Bool, preset: KeymapPreset = .gmail) {
        if isFocused {
            fill = Palette.surface
            stroke = Stroke(color: Palette.accent, width: 2)
            ring = Ring(color: Palette.accent.opacity(0.3), width: 3)
            keycap = "esc"
        } else {
            fill = Palette.inset
            stroke = nil
            ring = nil
            keycap = MailCommand.focusSearch.keycap(in: preset)
        }
    }
}
