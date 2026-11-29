import SwiftUI

/// The Appearance pane (Figma 16:1856): the theme, list options, the dock
/// badge, the density note, and the remote content card.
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
            VStack(alignment: .leading, spacing: 0) {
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
            }
            SettingsDivider()
            remoteContentCard
        }
    }

    /// The remote content card: padding 12/14, 6 apart, radius 10, bg/window,
    /// a 1 pt border/subtle.
    private var remoteContentCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                IconView(.shield, size: 14)
                    .frame(width: 14, height: 14)
                Text("Remote content")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
            }
            Text("Blocked by default. Load it per message from the note above the message.")
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}

/// The theme segmented control: 30 high, padding 2, segments 2 apart,
/// radius 8, bg/inset; segments 26 high, padding 4/14, radius 6; the
/// selected one bg/surface with Body Medium text/primary, the others Body text/secondary.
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
                        .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background(selected ? Palette.surface : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .frame(height: 30)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
