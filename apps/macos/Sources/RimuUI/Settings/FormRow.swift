import SwiftUI

/// How a form row sizes itself.
enum FormRowStyle {
    /// A General row: 36 high with its control centred, taller only when
    /// the control is (a caption under a checkbox).
    case compact
    /// A Reading row: 4 above and below whatever the control needs.
    case padded
}

/// A row of a settings form (Figma "General, form with one control edge"
/// and "Reading, form with one control edge"): the label in a 150 pt
/// column, right-aligned and ending in a colon (Body, text/primary), 12
/// before the control, which starts at the same left edge in every row. A
/// row that continues the group above it has an empty label. The label
/// sits on the control's first line: centred on a 30 pt pop-up or button,
/// level with an 18 pt checkbox title. The column grows with the text size.
struct FormRow<Control: View>: View {
    /// The label column's width (150 at Default, scaled with the text size).
    static var labelWidth: CGFloat { Metrics.scaled(150) }
    /// The space between the label column and the control.
    static var gap: CGFloat { 12 }

    /// The label without its colon; empty for a row that continues a group.
    let title: String
    /// The height of the control's first line at Default: 30 for a pop-up
    /// or a button, 18 for a checkbox or plain text.
    var controlHeight: CGFloat = 30
    /// How the row sizes itself.
    var style: FormRowStyle = .compact
    /// The control.
    @ViewBuilder let control: () -> Control

    /// Label and control.
    var body: some View {
        let line: CGFloat = Metrics.scaled(18)
        let insets: FormRowInsets = FormRowInsets(
            style: style, controlHeight: Metrics.scaled(controlHeight), line: line, rowHeight: Metrics.scaled(36))
        HStack(alignment: .top, spacing: Self.gap) {
            Text(Self.label(title))
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(width: Self.labelWidth, height: line, alignment: .trailing)
                .padding(.top, insets.label)
            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, insets.top)
        .padding(.bottom, insets.bottom)
        .frame(minHeight: insets.minHeight, alignment: .top)
    }

    /// The label as shown.
    ///
    /// - Parameter title: The label without its colon.
    /// - Returns: The label with a colon; empty for an empty label.
    static func label(_ title: String) -> String {
        title.isEmpty ? "" : "\(title):"
    }
}

/// The spaces of a form row.
struct FormRowInsets: Equatable {
    /// The space above the control.
    let top: CGFloat
    /// The space under the control.
    let bottom: CGFloat
    /// How far the label is pushed down to sit on the control's first line.
    let label: CGFloat
    /// The least height of the row, if it has one.
    let minHeight: CGFloat?

    /// Spaces given one by one.
    ///
    /// - Parameters:
    ///   - top: The space above the control.
    ///   - bottom: The space under the control.
    ///   - label: How far the label is pushed down.
    ///   - minHeight: The least height of the row, if it has one.
    init(top: CGFloat, bottom: CGFloat, label: CGFloat, minHeight: CGFloat?) {
        self.top = top
        self.bottom = bottom
        self.label = label
        self.minHeight = minHeight
    }

    /// The spaces of a row.
    ///
    /// - Parameters:
    ///   - style: How the row sizes itself.
    ///   - controlHeight: The height of the control's first line, at the text size.
    ///   - line: The height of the label's line, at the text size.
    ///   - rowHeight: The height of a compact row, at the text size.
    init(style: FormRowStyle, controlHeight: CGFloat, line: CGFloat, rowHeight: CGFloat) {
        self.label = max(0, (controlHeight - line) / 2)
        switch style {
        case .compact:
            // Figma: 36 high, the control's first line centred.
            self.top = max(3, (rowHeight - controlHeight) / 2)
            self.bottom = 3
            self.minHeight = rowHeight
        case .padded:
            self.top = 4
            self.bottom = 4
            self.minHeight = nil
        }
    }
}
