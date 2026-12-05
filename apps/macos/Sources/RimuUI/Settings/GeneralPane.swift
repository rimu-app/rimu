import SwiftUI

/// The General pane (Figma 241:36549): rows 36 high, 4 apart
/// (`SettingsRows`). "New mail from" (a pop-up of the accounts; only with
/// two or more), "Undo send" (a pop-up: Off, 5, 10, 20, 30 seconds) and
/// "Show mail in Spotlight" (a toggle). An open pop-up's menu (Figma
/// 243:32560, 243:32604) hangs under its row, right edges aligned
/// (`PopUpMenuHost`).
struct GeneralPane: View {
    /// The window model (the preferences, the accounts, the Spotlight feed).
    let model: AppModel

    /// The pane, with the open menu over it.
    var body: some View {
        SettingsPanel(title: SettingsPane.general.title) {
            SettingsRows {
                if model.showsNewMailAccountRow, let account = model.newMailAccount {
                    GeneralRow(title: "New mail from") {
                        PopUpButton(
                            title: AccountText.name(of: account),
                            dotIndex: model.sidebar.accounts.firstIndex { $0.id == account.id },
                            isOpen: isOpen(.newMailAccount)
                        ) { model.toggleGeneralMenu(.newMailAccount) }
                    }
                    .popUpMenuAnchor(.newMailAccount)
                }
                GeneralRow(title: "Undo send") {
                    PopUpButton(
                        title: GeneralSettings.undoSendTitle(model.general.undoSendSeconds), dotIndex: nil,
                        isOpen: isOpen(.undoSend)
                    ) { model.toggleGeneralMenu(.undoSend) }
                }
                .popUpMenuAnchor(.undoSend)
                GeneralRow(title: "Show mail in Spotlight") {
                    RimuToggle(
                        isOn: Binding(
                            get: { model.general.showsMailInSpotlight },
                            set: { model.setShowsMailInSpotlight($0) }
                        ), label: "Show mail in Spotlight")
                }
            }
        }
        .popUpMenuHost(model)
    }

    /// Whether a menu is the open one.
    ///
    /// - Parameter menu: The menu.
    /// - Returns: `true` while it is open.
    private func isOpen(_ menu: GeneralMenu) -> Bool {
        model.settings.generalMenu?.menu == menu
    }
}

/// A General row (Figma 241:36616): 36 high, the label (Body, text/primary)
/// filling the left, 16 before the control at the right, both centred.
struct GeneralRow<Control: View>: View {
    /// The label.
    let title: String
    /// The control at the right.
    @ViewBuilder let control: () -> Control

    /// Label and control.
    var body: some View {
        HStack(spacing: 16) {
            Text(title)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 18)
            control()
        }
        .frame(height: 36)
    }
}

/// A pop-up button (Figma 243:32540): 30 high with its 1 pt border/strong,
/// radius 6, bg/surface (bg/selected while its menu is open), padding 10
/// left and 8 right inside the border, 6 apart: an optional account icon, the
/// value (Body, text/primary) and a 12 pt chevron-down.
struct PopUpButton: View {
    /// The current value's label.
    let title: String
    /// The account's position for its icon, if the value is an account.
    let dotIndex: Int?
    /// Whether its menu is open.
    let isOpen: Bool
    /// Opens or closes the menu.
    let action: () -> Void

    /// Dot, value, chevron.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let dotIndex {
                    AccountIconView(index: dotIndex)
                }
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: 18)
                IconView(.chevronDown, size: 12, color: Palette.textSecondary)
                    .frame(width: 12, height: 12)
            }
            .padding(.leading, 11)
            .padding(.trailing, 9)
            .frame(height: 30)
            .background(isOpen ? Palette.selected : Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderStrong, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOpen ? [.isSelected] : [])
    }
}

/// A pop-up menu (Figma 243:32589): 180 wide, bg/elevated, a 1 pt
/// border/subtle, radius 8, the Popover shadow, padding 4 inside the border;
/// rows 28 high, radius 5, padding 5/8, 6 apart: an optional account icon,
/// the label (Body, text/primary) and a 14 pt check on the current value;
/// bg/hover on the highlighted row.
struct PopUpMenu: View {
    /// The menu's width.
    static let width: CGFloat = 180

    /// The rows.
    let rows: [GeneralMenuRow]
    /// The highlighted row.
    let highlighted: Int
    /// The pointer moved over a row.
    let onHover: (Int) -> Void
    /// A row was clicked.
    let onChoose: (Int) -> Void

    /// The menu card.
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                Button {
                    onChoose(index)
                } label: {
                    HStack(spacing: 6) {
                        if let dotIndex = row.dotIndex {
                            AccountIconView(index: dotIndex)
                        }
                        Text(row.title)
                            .font(Typography.body)
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                        if row.isCurrent {
                            IconView(.check, size: 14, color: Palette.textSecondary)
                                .frame(width: 14, height: 14)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(
                        index == highlighted ? Palette.hover : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside {
                        onHover(index)
                    }
                }
                .accessibilityAddTraits(row.isCurrent ? [.isSelected] : [])
            }
        }
        .padding(5)
        .frame(width: Self.width)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
        .accessibilityElement(children: .contain)
    }
}
