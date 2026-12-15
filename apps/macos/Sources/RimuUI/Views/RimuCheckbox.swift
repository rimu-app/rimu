import SwiftUI

/// The Figma "Checkbox": a 16×16 box, radius 4, with its label after it.
/// On, the box is filled with accent/default and carries a check mark
/// stroked 1.75 pt, round, in toggle/knob-on (white in every light set,
/// bg/window in every dark set); off, it has no fill and a 1.5 pt
/// border/control outline drawn inside. With Increase Contrast on the
/// outline is text/primary, 1 pt around a checked box. The box and its
/// label are one button, so a click on the label changes the value too,
/// and Space does while it has the keyboard. Assistive apps see a checkbox
/// with its value. The box grows with the text size.
struct RimuCheckbox<Label: View>: View {
    /// The value.
    @Binding var isOn: Bool
    /// The accessible label.
    let label: String
    /// The space between the box and the label.
    var spacing: CGFloat = 8
    /// The label after the box; its first line is centred on the box.
    @ViewBuilder let content: () -> Label
    /// Whether the system asks for less motion.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool

    /// The box and its label.
    var body: some View {
        Button {
            withAnimation(Motion.animation(.easeOut(duration: 0.12), reduce: reduceMotion)) { isOn.toggle() }
        } label: {
            HStack(alignment: .top, spacing: spacing) {
                CheckboxBox(isOn: isOn)
                    .padding(.vertical, (Metrics.scaled(CheckboxLook.lineHeight) - Metrics.scaled(CheckboxLook.side)) / 2)
                content()
            }
            // A target 4 pt larger on every side; the layout frame stays.
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(label, isOn: $isOn)
                .toggleStyle(.checkbox)
        }
    }
}

extension RimuCheckbox where Label == CheckboxTitle {
    /// A checkbox with a one-line title (Body, text/primary), 8 after the box.
    ///
    /// - Parameters:
    ///   - title: The title, which is also the accessible label unless `label` is given.
    ///   - label: The accessible label, when the title alone does not say what the box is for.
    ///   - isOn: The value.
    init(_ title: String, label: String? = nil, isOn: Binding<Bool>) {
        self.init(isOn: isOn, label: label ?? title) {
            CheckboxTitle(text: title)
        }
    }
}

/// A checkbox's one-line title: Body, text/primary, 18 high.
struct CheckboxTitle: View {
    /// The title.
    let text: String

    /// The title.
    var body: some View {
        Text(text)
            .font(Typography.body)
            .foregroundStyle(Palette.textPrimary)
            .lineLimit(1)
            .frame(height: Metrics.scaled(CheckboxLook.lineHeight))
    }
}

/// The box of a checkbox, without a label or a click.
struct CheckboxBox: View {
    /// Whether the box is checked.
    let isOn: Bool

    /// The box.
    var body: some View {
        let side: CGFloat = Metrics.scaled(CheckboxLook.side)
        let shape: RoundedRectangle = RoundedRectangle(cornerRadius: 4 * side / 16, style: .continuous)
        ZStack {
            if let fill = CheckboxLook.fill(isOn: isOn) {
                shape.fill(Palette.color(fill))
            }
            if let outline = CheckboxLook.outline(isOn: isOn, increasedContrast: DisplayContrast.shared.isIncreased) {
                shape.strokeBorder(Palette.color(outline.color), lineWidth: outline.width)
            }
            if let mark = CheckboxLook.mark(isOn: isOn) {
                CheckMark()
                    .stroke(
                        Palette.color(mark),
                        style: StrokeStyle(lineWidth: 1.75 * side / 16, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: side, height: side)
    }
}

/// A checkbox's colours in its states.
enum CheckboxLook {
    /// The box's side at the Default text size.
    static let side: CGFloat = 16
    /// The height of the label's first line at the Default text size.
    static let lineHeight: CGFloat = 18
    /// How far a checkbox's title starts after the box's left edge: the box
    /// and the 8 pt before the title. Captions under a title are indented by it.
    static var titleInset: CGFloat { Metrics.scaled(side) + 8 }

    /// An outline: its colour and its width, drawn inside the box.
    struct Outline: Equatable {
        /// The colour.
        let color: PaletteColor
        /// The line's width.
        let width: CGFloat
    }

    /// The box's fill.
    ///
    /// - Parameter isOn: Whether the box is checked.
    /// - Returns: `.accent` for a checked box; `nil` (no fill) for an empty one.
    static func fill(isOn: Bool) -> PaletteColor? {
        isOn ? .accent : nil
    }

    /// The check mark's colour.
    ///
    /// - Parameter isOn: Whether the box is checked.
    /// - Returns: `.toggleKnobOn` for a checked box; `nil` (no mark) for an empty one.
    static func mark(isOn: Bool) -> PaletteColor? {
        isOn ? .toggleKnobOn : nil
    }

    /// The box's outline.
    ///
    /// - Parameters:
    ///   - isOn: Whether the box is checked.
    ///   - increasedContrast: Whether Increase Contrast is on.
    /// - Returns: 1.5 pt of `.borderControl` around an empty box and none
    ///   around a checked one; with Increase Contrast, `.textPrimary`: 1.5 pt
    ///   around an empty box, 1 pt around a checked one.
    static func outline(isOn: Bool, increasedContrast: Bool) -> Outline? {
        switch (isOn, increasedContrast) {
        case (false, false):
            return Outline(color: .borderControl, width: 1.5)
        case (false, true):
            return Outline(color: .textPrimary, width: 1.5)
        case (true, false):
            return nil
        case (true, true):
            return Outline(color: .textPrimary, width: 1)
        }
    }
}

/// The check mark of a 16 pt box (Figma "Check"): from (4.2, 8.4) down to
/// (6.9, 11) and up to (11.8, 5.2), scaled to the box it is drawn in.
struct CheckMark: Shape {
    /// The mark's three points in a 16 pt box.
    static let points: [CGPoint] = [CGPoint(x: 4.2, y: 8.4), CGPoint(x: 6.9, y: 11), CGPoint(x: 11.8, y: 5.2)]

    /// The mark's path.
    ///
    /// - Parameter rect: The box.
    /// - Returns: The two strokes of the mark.
    func path(in rect: CGRect) -> Path {
        let scale: CGFloat = rect.width / 16
        var path: Path = Path()
        path.addLines(Self.points.map { CGPoint(x: rect.minX + $0.x * scale, y: rect.minY + $0.y * scale) })
        return path
    }
}
