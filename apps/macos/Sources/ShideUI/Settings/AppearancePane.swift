import SwiftUI

/// The Appearance pane (Figma 16:1856): the theme, a divider, then the
/// list options, the dock badge and the density note, 20 apart like every
/// panel child.
struct AppearancePane: View {
    /// The window model (dock badge refresh).
    let model: AppModel
    /// Theme and list options.
    @Bindable var appearance: AppearanceSettings
    /// The dock badge preference (shared with the Notifications pane).
    @Bindable var notifications: NotificationSettings

    /// The pane.
    var body: some View {
        SettingsPanel(title: SettingsPane.appearance.title) {
            // Figma: the label above the control, 8 apart.
            VStack(alignment: .leading, spacing: 8) {
                Text("Theme")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                ThemePicker(selection: appearance.theme) { theme in
                    appearance.theme = theme
                    appearance.applyTheme()
                }
            }
            SettingsDivider()
            SettingsRow(
                title: "Show snippets in the list", caption: "Two lines of preview under each subject",
                isOn: $appearance.showsSnippets)
            SettingsRow(title: "Group by day", caption: "Today, Yesterday, then dates", isOn: $appearance.groupsByDay)
            SettingsRow(
                title: "Unread count in the dock", caption: "Off keeps the dock quiet",
                isOn: Binding(
                    get: { notifications.showsDockBadge },
                    set: { value in
                        notifications.showsDockBadge = value
                        model.refreshBadge()
                    }
                ))
            SettingsNote(title: "Density", caption: "Comfortable and compact arrive with themes")
                .opacity(0.5)
        }
    }
}

/// The theme segmented control: 30 high, padding 2, segments 2 apart,
/// radius 8, bg/inset; segments 26 high, padding 4/14, radius 6; the
/// selected one bg/surface with Body Medium text/primary, the others Body
/// text/secondary (text/primary under the pointer, on bg/hover while pressed).
struct ThemePicker: View {
    /// The selected theme.
    let selection: Theme
    /// Called with the chosen theme.
    let onSelect: (Theme) -> Void

    /// The segments.
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Theme.allCases, id: \.self) { theme in
                let selected: Bool = theme == selection
                Button {
                    onSelect(theme)
                } label: {
                    Text(theme.title)
                        .font(selected ? Typography.bodyMedium : Typography.body)
                }
                .buttonStyle(ThemeSegmentStyle(isSelected: selected))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .frame(height: 30)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A theme segment's look in its states (Figma "Theme segments").
struct ThemeSegmentStyle: ButtonStyle {
    /// Whether the segment is the selected theme.
    let isSelected: Bool

    /// The segment.
    ///
    /// - Parameter configuration: The label and pressed state.
    /// - Returns: The styled segment.
    func makeBody(configuration: Configuration) -> some View {
        HoverReader { hovering in
            configuration.label
                .foregroundStyle(isSelected || hovering || configuration.isPressed ? Palette.textPrimary : Palette.textSecondary)
                .padding(.vertical, 4)
                .padding(.horizontal, 14)
                .frame(height: 26)
                .background(
                    fill(pressed: configuration.isPressed),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
    }

    /// bg/surface when selected, bg/hover while pressed, else none.
    ///
    /// - Parameter pressed: Whether the segment is pressed.
    /// - Returns: The fill.
    private func fill(pressed: Bool) -> Color {
        if isSelected {
            return Palette.surface
        }
        return pressed ? Palette.hover : Color.clear
    }
}

/// A settings row without a control (Density): title over caption, padding 4.
struct SettingsNote: View {
    /// The title.
    let title: String
    /// The caption.
    let caption: String

    /// Title and caption.
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
            Text(caption)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
