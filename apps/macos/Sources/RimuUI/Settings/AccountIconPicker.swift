import SwiftUI

/// The "Icon or shape" field of an account's details (Figma "Icon or shape
/// field"): the label (Callout, text/secondary), 6 below it the row of the
/// sixteen account icons, 6 below that the row of the six shapes, which the
/// six colours follow while a shape is chosen, unless the theme draws them all
/// alike. It is one choice across both rows. A click chooses and saves at once;
/// with the keyboard on a row, the left and right arrows move the choice along it.
struct AccountIconField: View {
    /// The account.
    let accountID: Int64
    /// Every account's icon or shape (the app's by default).
    var store: AccountIconStore = .shared

    /// Label over the picker rows.
    var body: some View {
        let mark: AccountMark = store.mark(for: accountID)
        VStack(alignment: .leading, spacing: 6) {
            SettingsFieldLabel(text: "Icon or shape")
            AccountIconPicker(chosen: mark.icon) { icon in
                store.choose(icon, for: accountID)
            }
            AccountShapePicker(
                chosen: mark.shape,
                onChooseKind: { kind in store.choose(kind, for: accountID) },
                onChooseColor: { color in store.choose(color, for: accountID) })
        }
    }
}

extension AccountMark {
    /// The icon, or `nil` for a shape.
    var icon: Icon? {
        switch self {
        case .icon(let icon): return icon
        case .shape: return nil
        }
    }

    /// The shape, or `nil` for an icon.
    var shape: AccountShape? {
        switch self {
        case .icon: return nil
        case .shape(let shape): return shape
        }
    }
}

/// The icon row: one 28 pt cell per icon in `AccountIcons.choices`, 4 apart.
struct AccountIconPicker: View {
    /// The chosen icon; `nil` while a shape is chosen.
    let chosen: Icon?
    /// Chooses an icon.
    let onChoose: (Icon) -> Void

    /// The row of cells.
    var body: some View {
        AccountChoiceRow(label: "Icon", choices: AccountIcons.choices, chosen: chosen, onChoose: onChoose) { icon in
            AccountIconCell(icon: icon, isChosen: icon == chosen) {
                onChoose(icon)
            }
        }
    }
}

/// The shape row: the six shapes in text/secondary, the chosen one in its
/// own colour, and, only while one is chosen, a 1x16 border/subtle divider
/// with 6 on either side and that shape in each of the six colours. A theme
/// with one colour for all shapes (Mono) has no divider and no colours; the
/// account keeps its colour for the next theme.
struct AccountShapePicker: View {
    /// The chosen shape; `nil` while an icon is chosen.
    let chosen: AccountShape?
    /// Chooses a shape.
    let onChooseKind: (AccountShapeKind) -> Void
    /// Chooses a colour.
    let onChooseColor: (AccountShapeColor) -> Void

    /// The row of cells.
    var body: some View {
        HStack(spacing: 4) {
            AccountChoiceRow(
                label: "Shape", choices: AccountShapeKind.allCases, chosen: chosen?.kind, onChoose: onChooseKind
            ) { kind in
                let color: AccountShapeColor? = chosen?.kind == kind ? chosen?.color : nil
                AccountChoiceCell(label: kind.title, isChosen: color != nil, onChoose: { onChooseKind(kind) }) {
                    AccountShapeView(kind, color: color?.color ?? Palette.textSecondary, size: Metrics.scaled(16))
                }
            }
            if let chosen, !ActiveTheme.shared.theme.hasOneShapeColor {
                Rectangle()
                    .fill(Palette.borderSubtle)
                    .frame(width: 1, height: Metrics.scaled(16))
                    .padding(.horizontal, 6)
                    .accessibilityHidden(true)
                AccountChoiceRow(
                    label: "Colour", choices: AccountShapeColor.allCases, chosen: chosen.color, onChoose: onChooseColor
                ) { color in
                    AccountChoiceCell(
                        label: color.title, isChosen: color == chosen.color, onChoose: { onChooseColor(color) }
                    ) {
                        AccountShapeView(chosen.kind, color: color.color, size: Metrics.scaled(16))
                    }
                }
            }
        }
    }
}

/// A row of cells 4 apart that takes the keyboard as one control: the left
/// and right arrows move the choice along it, stopping at its ends.
struct AccountChoiceRow<Choice: Hashable, Cell: View>: View {
    /// What VoiceOver calls the row.
    let label: String
    /// The cells' choices in order.
    let choices: [Choice]
    /// The chosen one; `nil` when the row has none.
    let chosen: Choice?
    /// Chooses one.
    let onChoose: (Choice) -> Void
    /// Draws the cell of a choice.
    @ViewBuilder let cell: (Choice) -> Cell

    /// The row of cells.
    var body: some View {
        HStack(spacing: 4) {
            ForEach(choices, id: \.self) { choice in
                cell(choice)
            }
        }
        .focusable()
        .onKeyPress(.leftArrow) {
            onChoose(AccountPickerRow.neighbour(of: chosen, in: choices, step: -1))
            return .handled
        }
        .onKeyPress(.rightArrow) {
            onChoose(AccountPickerRow.neighbour(of: chosen, in: choices, step: 1))
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// An icon's cell: the icon at 16 pt in text/secondary, its lines in
/// text/accent when chosen.
struct AccountIconCell: View {
    /// The icon.
    let icon: Icon
    /// Whether it is what the account shows.
    let isChosen: Bool
    /// Chooses it.
    let onChoose: () -> Void

    /// The cell.
    var body: some View {
        AccountChoiceCell(label: icon.rawValue, isChosen: isChosen, onChoose: onChoose) {
            IconView(icon, size: Metrics.scaled(16), color: isChosen ? Palette.textAccent : Palette.textSecondary)
        }
    }
}

/// One cell of the picker: 28x28, radius 6, its drawing centred; bg/hover
/// under the pointer; chosen: accent/soft fill and a 1 pt accent/default
/// border inside.
struct AccountChoiceCell<Content: View>: View {
    /// What VoiceOver calls the cell.
    let label: String
    /// Whether it is chosen.
    let isChosen: Bool
    /// Chooses it.
    let onChoose: () -> Void
    /// The icon or shape in it.
    @ViewBuilder let content: () -> Content

    /// The cell.
    var body: some View {
        Button(action: onChoose) {
            HoverReader { hovering in
                content()
                    .frame(width: Metrics.scaled(28), height: Metrics.scaled(28))
                    .background(fill(hovering: hovering), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        if isChosen {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.accent, lineWidth: 1)
                        }
                    }
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isChosen ? [.isSelected] : [])
    }

    /// The cell's fill.
    ///
    /// - Parameter hovering: Whether the pointer is over the cell.
    /// - Returns: accent/soft when chosen, bg/hover under the pointer, else none.
    private func fill(hovering: Bool) -> Color {
        if isChosen {
            return Palette.accentSoft
        }
        return hovering ? Palette.hover : Color.clear
    }
}
