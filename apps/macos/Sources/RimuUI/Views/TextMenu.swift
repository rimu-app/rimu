import SwiftUI

/// One line of a `TextMenuCard`.
struct TextMenuRow: Identifiable, Equatable {
    /// What kind of line it is.
    enum Kind: Equatable {
        /// A line that can be chosen.
        case item
        /// A 1 pt line between two groups.
        case separator
        /// A grey line that only says something ("No templates yet").
        case note
    }

    /// Identifies the line.
    let id: String
    /// The kind.
    let kind: Kind
    /// The text.
    let title: String
    /// The grey text at the right, if any (an example).
    let trailing: String?
    /// The keycap at the right, if any: the key that does the same.
    var key: String? = nil
    /// Whether the line carries the menu's check; `nil` in a menu without
    /// a check (the line then has no room for one).
    var checked: Bool? = nil
    /// Whether the line can be chosen; one that cannot is drawn in
    /// text/tertiary, is not highlighted and is passed over by the arrow keys.
    var isEnabled: Bool = true
    /// Whether a separator's line runs the whole width of the lines
    /// ("Image size menu" 619:82182); otherwise it is inset 8 at both ends.
    var spansWidth: Bool = false

    /// A line that can be chosen.
    ///
    /// - Parameters:
    ///   - id: Its identity.
    ///   - title: Its text.
    ///   - trailing: The grey text at its right, if any.
    ///   - key: The keycap at its right, if any.
    /// - Returns: The line.
    static func item(_ id: String, _ title: String, trailing: String? = nil, key: String? = nil) -> TextMenuRow {
        TextMenuRow(id: id, kind: .item, title: title, trailing: trailing, key: key)
    }

    /// A line of a menu that marks its current choice with a check.
    ///
    /// - Parameters:
    ///   - id: Its identity.
    ///   - title: Its text.
    ///   - trailing: The grey text at its right, if any.
    ///   - checked: Whether it is the current choice.
    ///   - isEnabled: Whether it can be chosen; it can unless given.
    /// - Returns: The line.
    static func choice(
        _ id: String, _ title: String, trailing: String? = nil, checked: Bool, isEnabled: Bool = true
    ) -> TextMenuRow {
        TextMenuRow(id: id, kind: .item, title: title, trailing: trailing, checked: checked, isEnabled: isEnabled)
    }

    /// A separator line.
    ///
    /// - Parameters:
    ///   - id: Its identity.
    ///   - spansWidth: Whether the line runs the whole width of the lines; inset 8 unless given.
    /// - Returns: The line.
    static func separator(_ id: String, spansWidth: Bool = false) -> TextMenuRow {
        TextMenuRow(id: id, kind: .separator, title: "", trailing: nil, spansWidth: spansWidth)
    }

    /// Whether the line is one the menu can choose: an item that is enabled.
    var isChoosable: Bool {
        kind == .item && isEnabled
    }

    /// A grey line that cannot be chosen.
    ///
    /// - Parameters:
    ///   - id: Its identity.
    ///   - title: Its text.
    /// - Returns: The line.
    static func note(_ id: String, _ title: String) -> TextMenuRow {
        TextMenuRow(id: id, kind: .note, title: title, trailing: nil)
    }
}

/// A menu of text lines in the app's menu style (Figma "Templates menu"
/// 557:70213 and "Insert Field menu" 560:70991): radius 8, bg/elevated, a
/// 1 pt border/subtle, the Popover shadow, padding 4 inside the border;
/// lines 28 high (padding 5/8, radius 5, Body, text/primary), the
/// highlighted one on bg/hover, an example at the right in Caption
/// text/tertiary 8 from the title, or a key's keycap; a separator is 9 high with a 1 pt
/// border/subtle line inset 8; a note is a line in text/tertiary. In a menu
/// with a check ("Image size menu" 590:76377) every line ends with a 14 pt
/// place for it, 8 from the text, and the current choice has the check
/// there in text/secondary.
struct TextMenuCard: View {
    /// The height of a line (28 at Default, scaled with the text size).
    static var rowHeight: CGFloat { Metrics.scaled(28) }
    /// The height of a separator.
    static let separatorHeight: CGFloat = 9
    /// The padding around the lines, the 1 pt border included.
    static let inset: CGFloat = 5

    /// The lines.
    let rows: [TextMenuRow]
    /// The highlighted line.
    let highlighted: String?
    /// The card's width.
    let width: CGFloat
    /// What VoiceOver names the menu.
    let name: String
    /// The pointer moved over a line.
    let onHover: (String) -> Void
    /// A line was clicked.
    let onChoose: (String) -> Void

    /// The height of a card.
    ///
    /// - Parameter rows: Its lines.
    /// - Returns: The height, border and padding included.
    static func height(of rows: [TextMenuRow]) -> CGFloat {
        rows.reduce(2 * inset) { total, row in
            switch row.kind {
            case .item, .note: return total + rowHeight
            case .separator: return total + separatorHeight
            }
        }
    }

    /// The card.
    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                switch row.kind {
                case .item:
                    if row.isEnabled {
                        item(row)
                    } else {
                        line(row, color: Palette.textTertiary)
                            .menuItemAccessibility(
                                title: row.title, trailing: row.trailing, selected: false, checked: row.checked ?? false,
                                focusOnOpen: false
                            )
                            .disabled(true)
                    }
                case .separator:
                    Rectangle()
                        .fill(Palette.borderSubtle)
                        .frame(height: 1)
                        .padding(.vertical, 4)
                        .padding(.horizontal, row.spansWidth ? 0 : 8)
                        .accessibilityHidden(true)
                case .note:
                    line(row, color: Palette.textTertiary)
                }
            }
        }
        .padding(Self.inset)
        .frame(width: width)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
        .menuAccessibility(label: name)
    }

    /// A line that can be chosen.
    ///
    /// - Parameter row: The line.
    /// - Returns: The line as a button.
    private func item(_ row: TextMenuRow) -> some View {
        Button {
            onChoose(row.id)
        } label: {
            line(row, color: Palette.textPrimary)
                .background(
                    highlighted == row.id ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                onHover(row.id)
            }
        }
        .menuItemAccessibility(
            title: row.title, trailing: row.trailing ?? row.key.map(MenuAccessibility.spokenKey),
            selected: highlighted == row.id, checked: row.checked ?? false,
            focusOnOpen: row.id == (highlighted ?? rows.first { $0.isChoosable }?.id))
    }

    /// The text of a line, with its example.
    ///
    /// - Parameters:
    ///   - row: The line.
    ///   - color: The title's colour.
    /// - Returns: The line's content, 28 high.
    private func line(_ row: TextMenuRow, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(row.title)
                .font(Typography.body)
                .foregroundStyle(color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let trailing = row.trailing {
                Text(trailing)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
            }
            if let key = row.key {
                Keycap(text: key)
            }
            if let checked = row.checked {
                ZStack {
                    if checked {
                        IconView(.check, size: Metrics.scaled(14), color: Palette.textSecondary)
                    }
                }
                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
    }
}
