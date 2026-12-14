import SwiftUI

/// The "Icon" field of an account's details (Figma 16:1629, "Icon field"):
/// the label (Callout, text/secondary), 6 below it one row of the sixteen
/// account icons, 4 apart. A click chooses and saves at once; with the
/// keyboard on the row, the left and right arrows move the choice along it.
struct AccountIconField: View {
    /// The account.
    let accountID: Int64
    /// Every account's icon (the app's by default).
    var store: AccountIconStore = .shared

    /// Label over the picker row.
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsFieldLabel(text: "Icon")
            AccountIconPicker(chosen: store.icon(for: accountID)) { icon in
                store.choose(icon, for: accountID)
            }
        }
    }
}

/// The picker row: one 28 pt cell per icon in `AccountIcons.choices`, 4 apart.
struct AccountIconPicker: View {
    /// The chosen icon.
    let chosen: Icon
    /// Chooses an icon.
    let onChoose: (Icon) -> Void

    /// The row of cells.
    var body: some View {
        HStack(spacing: 4) {
            ForEach(AccountIcons.choices, id: \.self) { icon in
                AccountIconCell(icon: icon, isChosen: icon == chosen) {
                    onChoose(icon)
                }
            }
        }
        .focusable()
        .onKeyPress(.leftArrow) {
            onChoose(AccountIcons.neighbour(of: chosen, step: -1))
            return .handled
        }
        .onKeyPress(.rightArrow) {
            onChoose(AccountIcons.neighbour(of: chosen, step: 1))
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Icon")
    }
}

/// One cell of the picker: 28x28, radius 6, the icon at 16 pt centred in
/// text/secondary; bg/hover under the pointer; chosen: accent/soft fill, a
/// 1 pt accent/default border inside, the icon's lines in text/accent.
struct AccountIconCell: View {
    /// The icon.
    let icon: Icon
    /// Whether it is the account's icon.
    let isChosen: Bool
    /// Chooses it.
    let onChoose: () -> Void

    /// The cell.
    var body: some View {
        Button(action: onChoose) {
            HoverReader { hovering in
                IconView(icon, size: Metrics.scaled(16), color: isChosen ? Palette.textAccent : Palette.textSecondary)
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
        .accessibilityLabel(icon.rawValue)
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
