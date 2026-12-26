import SwiftUI
import UniformTypeIdentifiers

/// The Appearance pane (Figma 16:1856, with themes 205:25198, "Darken light
/// emails" 424:50908 and 424:51061, "Text size" in "34 · Accessibility,
/// visible fixes"): the import failure banner when there is one, Mode, Text
/// size, the Theme picker, a divider, then
/// the list options and "Darken light emails", 20 apart like every panel child.
/// Dropping a .json file on the pane imports it; leaving the pane clears the
/// failure banner. The dock badge lives in the Notifications pane.
struct AppearancePane: View {
    /// The window model (Mode, themes, undo).
    let model: AppModel
    /// The file panels (injected for tests and snapshots).
    var panels: ThemePanels = .live

    /// The pane.
    var body: some View {
        @Bindable var appearance: AppearanceSettings = model.appearance
        SettingsPanel(title: SettingsPane.appearance.title) {
            if let failure = model.themes.importFailure {
                StatusBanner(content: failure.banner)
            }
            // Figma: the label above the control, 8 apart.
            VStack(alignment: .leading, spacing: 8) {
                Text("Mode")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                ModePicker(selection: appearance.mode) { mode in
                    model.setAppearanceMode(mode)
                }
            }
            // Figma "Text size": the label, the control and the caption, 8 apart.
            VStack(alignment: .leading, spacing: 8) {
                Text("Text size")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                TextSizePicker(selection: appearance.textSize) { size in
                    model.setTextSize(size)
                }
                Text("Lists, menus and headers. Email text has its own size in Reading.")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
            }
            ThemePickerView(model: model, library: model.themes, panels: panels)
            SettingsDivider()
            // Figma: the rows are 4 apart.
            SettingsRows {
                SettingsRow(
                    title: "Titles under icons", caption: "When the window is wide enough",
                    isOn: $appearance.showsIconTitles)
                SettingsRow(
                    title: "Show snippets in the list", caption: "One line of preview under each subject",
                    isOn: $appearance.showsSnippets)
                SettingsRow(title: "Group by day", caption: "Today, Yesterday, then dates", isOn: $appearance.groupsByDay)
                SettingsRow(
                    title: "Sender avatars", caption: "Initials in the list", isOn: $appearance.showsSenderAvatars)
                // Figma "Settings · Appearance, company logos". Without avatars there is nothing to show a logo on.
                SettingsRow(
                    title: "Company logos", caption: "Asks the sender's website for its logo",
                    isOn: $appearance.showsCompanyLogos
                )
                .disabled(!appearance.showsSenderAvatars)
                SettingsRow(
                    title: "Darken light emails",
                    caption: "In dark mode, show emails made for a white page in dark colors",
                    isOn: $appearance.darkensLightEmails)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil, perform: drop)
        .onDisappear { model.themes.clearImportFailure() }
    }

    /// Import the first dropped .json file.
    ///
    /// - Parameter providers: The dropped items.
    /// - Returns: Whether a file URL was offered.
    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) })
        else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url, url.pathExtension.lowercased() == "json" else { return }
            Task { @MainActor in model.importTheme(from: url) }
        }
        return true
    }
}

/// The Mode segmented control (see `SegmentPicker`).
struct ModePicker: View {
    /// The selected Mode.
    let selection: AppearanceMode
    /// Called with the chosen Mode.
    let onSelect: (AppearanceMode) -> Void

    /// The segments.
    var body: some View {
        SegmentPicker(options: AppearanceMode.allCases, selection: selection, title: \.title, onSelect: onSelect)
    }
}

/// The Text size segmented control (see `SegmentPicker`), read by
/// VoiceOver as "Text size" with the selected size.
struct TextSizePicker: View {
    /// The selected size.
    let selection: TextSize
    /// Called with the chosen size.
    let onSelect: (TextSize) -> Void

    /// The segments.
    var body: some View {
        SegmentPicker(options: TextSize.allCases, selection: selection, title: \.title, onSelect: onSelect)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Text size")
            .accessibilityValue(selection.title)
    }
}

/// A segmented control (Appearance "Mode" and "Text size", Shortcuts "Preset"): 30 high,
/// padding 2, segments 2 apart, radius 8, bg/inset; segments 26 high,
/// padding 4/14, radius 6; the selected one bg/surface with Body Medium
/// text/primary, the others Body text/secondary (text/primary under the
/// pointer, on bg/hover while pressed).
struct SegmentPicker<Option: Hashable>: View {
    /// The choices, in order.
    let options: [Option]
    /// The selected choice.
    let selection: Option
    /// A choice's label.
    let title: (Option) -> String
    /// Called with the chosen choice.
    let onSelect: (Option) -> Void

    /// The segments.
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected: Bool = option == selection
                Button {
                    onSelect(option)
                } label: {
                    Text(title(option))
                        .font(selected ? Typography.bodyMedium : Typography.body)
                }
                .buttonStyle(ModeSegmentStyle(isSelected: selected))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .frame(height: Metrics.scaled(30))
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A Mode segment's look in its states (Figma "Theme segments").
struct ModeSegmentStyle: ButtonStyle {
    /// Whether the segment is the selected Mode.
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
                .frame(height: Metrics.scaled(26))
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
