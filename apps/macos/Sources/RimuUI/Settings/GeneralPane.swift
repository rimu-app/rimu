import SwiftUI

/// The General pane (Figma "Settings · General, form with one control
/// edge"): a form (`FormRow`), rows 36 high and 4 apart (`SettingsRows`),
/// every control starting at one left edge. "Default mail app:"
/// (`DefaultMailAppRow`), "New mail from:" (a pop-up of the accounts; only
/// with two or more), "Undo send:" (a pop-up: Off, 5, 10, 20, 30 seconds),
/// "Show quoted messages:" (a pop-up: None, 1 level, 2 levels, All),
/// "Reply and forward in:" (a pop-up: Quick reply, Full editor, Full editor
/// in Zen; Figma 731:4),
/// "Compose:" with the checkbox "Warn about missing attachments" and under
/// it "Reduce file size of new images" (Figma "Settings · General, reduce
/// new images": a row without a label),
/// "Search:" with the checkbox "Show mail in Spotlight" and under it
/// "Search by meaning" (`SearchByMeaningRow`) and "Search encrypted mail" (`SearchEncryptedMailRow`),
/// "Backup:" (`BackupRow`; a failure shows as a banner over the form), then "Updates:" with
/// "Update automatically" and under it the version with "Check for
/// Updates" (`UpdateRows`; not in a build from the App Store, Figma
/// 702:99537), and "Privacy:" (`PrivacyPolicyRow`). An open pop-up's menu
/// hangs under its button, left edges aligned (`PopUpMenuHost`).
struct GeneralPane: View {
    /// The window model (the preferences, the accounts, the Spotlight feed).
    let model: AppModel
    /// Whether Rimu is the Mac's mail app (the first row).
    var mailApp: DefaultMailApp = .shared
    /// The app's updates (the two rows before the last).
    var updates: UpdatesModel = .shared

    /// The pane, with the open menu over it.
    var body: some View {
        SettingsPanel(title: SettingsPane.general.title) {
            if let failure = model.backup.failure {
                StatusBanner(content: failure)
            }
            if let omission = model.backup.omission {
                StatusBanner(content: omission, icon: .draft)
            }
            SettingsRows {
                DefaultMailAppRow(mailApp: mailApp)
                if model.showsNewMailAccountRow, let account = model.newMailAccount {
                    FormRow(title: "New mail from") {
                        PopUpButton(
                            title: AccountText.name(of: account),
                            dotIndex: model.sidebar.accounts.firstIndex { $0.id == account.id },
                            isOpen: isOpen(.newMailAccount),
                            accessibilityName: GeneralMenu.newMailAccount.accessibilityName
                        ) { model.toggleGeneralMenu(.newMailAccount) }
                        .popUpMenuAnchor(.newMailAccount)
                    }
                }
                FormRow(title: "Undo send") {
                    PopUpButton(
                        title: GeneralSettings.undoSendTitle(model.general.undoSendSeconds), dotIndex: nil,
                        isOpen: isOpen(.undoSend), accessibilityName: GeneralMenu.undoSend.accessibilityName
                    ) { model.toggleGeneralMenu(.undoSend) }
                    .popUpMenuAnchor(.undoSend)
                }
                FormRow(title: "Show quoted messages") {
                    PopUpButton(
                        title: model.general.shownQuotes.title, dotIndex: nil, isOpen: isOpen(.quotedMessages),
                        accessibilityName: GeneralMenu.quotedMessages.accessibilityName
                    ) { model.toggleGeneralMenu(.quotedMessages) }
                    .popUpMenuAnchor(.quotedMessages)
                }
                FormRow(title: "Reply and forward in") {
                    PopUpButton(
                        title: model.general.replyEditor.title, dotIndex: nil, isOpen: isOpen(.replyEditor),
                        accessibilityName: GeneralMenu.replyEditor.accessibilityName
                    ) { model.toggleGeneralMenu(.replyEditor) }
                    .popUpMenuAnchor(.replyEditor)
                }
                FormRow(title: "Compose", controlHeight: CheckboxLook.lineHeight) {
                    RimuCheckbox(
                        "Warn about missing attachments",
                        isOn: Binding(
                            get: { model.general.warnsAboutMissingAttachments },
                            set: { model.setWarnsAboutMissingAttachments($0) }
                        ))
                }
                FormRow(title: "", controlHeight: CheckboxLook.lineHeight) {
                    RimuCheckbox(
                        "Reduce file size of new images",
                        isOn: Binding(
                            get: { model.general.reducesNewImages },
                            set: { model.general.reducesNewImages = $0 }
                        ))
                }
                FormRow(title: "Search", controlHeight: CheckboxLook.lineHeight) {
                    RimuCheckbox(
                        "Show mail in Spotlight",
                        isOn: Binding(
                            get: { model.general.showsMailInSpotlight },
                            set: { model.setShowsMailInSpotlight($0) }
                        ))
                }
                SearchByMeaningRow(model: model)
                SearchEncryptedMailRow(model: model)
                BackupRow(model: model)
                if Distribution.current.updatesItself {
                    UpdateRows(updates: updates)
                }
                PrivacyPolicyRow(openURL: model.openURL)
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

/// A pop-up button (Figma 243:32540): 30 high with its 1 pt border/control,
/// radius 6, bg/surface (bg/selected while its menu is open), padding 10
/// left and 8 right inside the border, 6 apart: an optional account icon or
/// 14 pt icon, the value (Body, text/primary) and a 12 pt chevron-down. In
/// the rule editor (Figma 367:44274) it can fill the width it is given, the
/// value then filling the space before the chevron, and the Account field's
/// is 32 high like the text field beside it.
struct PopUpButton: View {
    /// The current value's label.
    let title: String
    /// The account's position for its icon, if the value is an account.
    let dotIndex: Int?
    /// Whether its menu is open.
    let isOpen: Bool
    /// A 14 pt icon before the value (a rule's label or folder), if any.
    var icon: Icon? = nil
    /// Whether the button fills the width it is given (else it hugs its value).
    var fillsWidth: Bool = false
    /// The button's height.
    var height: CGFloat = Metrics.scaled(30)
    /// The setting's name, which VoiceOver reads as the button's label
    /// with the value as its value; `nil` reads the value alone.
    var accessibilityName: String? = nil
    /// Opens or closes the menu.
    let action: () -> Void

    /// The button's label and value for VoiceOver.
    private var accessibility: PopUpButtonAccessibility {
        PopUpButtonAccessibility(name: accessibilityName, title: title)
    }

    /// Dot or icon, value, chevron.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let dotIndex {
                    AccountIconView(index: dotIndex)
                }
                if let icon {
                    IconView(icon, size: Metrics.scaled(14), color: Palette.textSecondary)
                        .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                }
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
                    .frame(height: Metrics.scaled(18))
                IconView(.chevronDown, size: Metrics.scaled(12), color: Palette.textSecondary)
                    .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
            }
            .padding(.leading, 11)
            .padding(.trailing, 9)
            .frame(height: height)
            .background(isOpen ? Palette.selected : Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility.label)
        .accessibilityValue(accessibility.value ?? "")
        .accessibilityAddTraits(isOpen ? [.isSelected] : [])
        .menuOpenerAccessibility(isOpen: isOpen)
    }
}

/// A pop-up menu (Figma 243:32589): 180 wide, bg/elevated, a 1 pt
/// border/subtle, radius 8, the Popover shadow, padding 4 inside the border;
/// rows 28 high, radius 5, padding 5/8, 6 apart: an optional account icon
/// or 14 pt icon, the label (Body, text/primary) and a 14 pt check on the
/// current value; bg/hover on the highlighted row. The rule editor's menus
/// (Figma 367:44483, 370:44928) have their own widths, and its list of
/// labels or folders scrolls after `maxVisibleRows` rows.
struct PopUpMenu: View {
    // The measures belong to no actor: placements work them out as plain values.

    /// The usual width of a menu (180 at Default, scaled with the text size).
    nonisolated static var width: CGFloat { Metrics.scaled(180) }
    /// The height of a row (28 at Default, scaled with the text size).
    nonisolated static var rowHeight: CGFloat { Metrics.scaled(28) }
    /// The padding around the rows, the 1 pt border included.
    nonisolated static let inset: CGFloat = 5

    /// The rows.
    let rows: [GeneralMenuRow]
    /// The highlighted row; `nil` highlights none.
    let highlighted: Int?
    /// The menu's width.
    var width: CGFloat = PopUpMenu.width
    /// The most rows shown at once; more scroll. `nil` shows every row.
    var maxVisibleRows: Int? = nil
    /// How much of the next row shows under the last whole one while the
    /// menu scrolls (Figma 455:54428 shows 12 pt of the ninth row).
    var peek: CGFloat = 0
    /// What VoiceOver names the menu: the setting's name.
    var accessibilityName: String = "Menu"
    /// The pointer moved over a row.
    let onHover: (Int) -> Void
    /// A row was clicked.
    let onChoose: (Int) -> Void

    /// The height of a menu.
    ///
    /// - Parameters:
    ///   - rowCount: How many rows it has.
    ///   - maxVisibleRows: The most rows shown at once, if limited.
    ///   - peek: How much of the next row shows while the menu scrolls.
    /// - Returns: The card's height, border and padding included.
    nonisolated static func height(rowCount: Int, maxVisibleRows: Int?, peek: CGFloat = 0) -> CGFloat {
        let shown: Int = min(rowCount, maxVisibleRows ?? rowCount)
        return CGFloat(shown) * rowHeight + (shown < rowCount ? peek : 0) + 2 * inset
    }

    /// The menu card.
    var body: some View {
        Group {
            if let maxVisibleRows, rows.count > maxVisibleRows {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        rowList
                    }
                    .frame(height: CGFloat(maxVisibleRows) * Self.rowHeight + peek)
                    .onChange(of: highlighted, initial: true) { _, index in
                        if let index {
                            proxy.scrollTo(index)
                        }
                    }
                }
            } else {
                rowList
            }
        }
        .padding(Self.inset)
        .frame(width: width)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
        .menuAccessibility(label: accessibilityName)
    }

    /// The row VoiceOver focus moves to when the menu opens: the
    /// highlighted one, else the first that can be chosen.
    private var openingFocus: Int {
        highlighted ?? rows.firstIndex(where: \.isEnabled) ?? 0
    }

    /// The rows in a column.
    private var rowList: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                Button {
                    onChoose(index)
                } label: {
                    HStack(spacing: 6) {
                        if let dotIndex = row.dotIndex {
                            AccountIconView(index: dotIndex)
                        }
                        if let icon = row.icon {
                            IconView(icon, size: Metrics.scaled(14), color: Palette.textSecondary)
                                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                        }
                        Text(row.title)
                            .font(Typography.body)
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: Metrics.scaled(18), alignment: .leading)
                        if row.isCurrent {
                            IconView(.check, size: Metrics.scaled(14), color: Palette.textSecondary)
                                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: Self.rowHeight)
                    .background(
                        index == highlighted ? Palette.hover : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!row.isEnabled)
                .opacity(row.isEnabled ? 1 : 0.45)
                .onHover { inside in
                    if inside {
                        onHover(index)
                    }
                }
                .menuItemAccessibility(
                    title: row.title, selected: index == highlighted, checked: row.isCurrent,
                    focusOnOpen: index == openingFocus)
                .id(index)
            }
        }
    }
}
