import SwiftUI

/// The Theme picker under Mode (Figma 205:25198 / 205:25402, frame "Theme"):
/// "Theme" (Body, text/primary), then a wrapping row of cards 12 apart (the
/// built-ins, the imported themes in import order, the "Import…" card), then
/// the link "Export this theme" (Callout, text/accent), all 8 apart.
struct ThemePickerView: View {
    /// The window model (selection, removal, import, export).
    let model: AppModel
    /// The themes.
    let library: ThemeLibrary
    /// The file panels.
    let panels: ThemePanels
    /// The window's appearance: the cards draw each theme's set for it.
    @Environment(\.colorScheme) private var colorScheme: ColorScheme
    /// The name of the theme card with keyboard focus, if any (Tab reaches
    /// the cards, Space chooses the focused one).
    @FocusState private var focusedCard: String?

    /// Label, cards and export link.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Theme")
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .frame(height: Metrics.scaled(18))
            WrapLayout(spacing: 12, lineSpacing: 12) {
                ForEach(library.themes) { theme in
                    ThemeCard(
                        theme: theme, appearance: colorScheme == .dark ? .dark : .light,
                        isSelected: theme.name == library.active.name,
                        // A snapshot app has no key window, so `RIMU_SNAPSHOT_THEME_FOCUS=1` draws the active card focused.
                        isFocused: focusedCard == theme.name
                            || (DevSnapshot.focusesThemeCard() && theme.name == library.active.name),
                        onSelect: { model.selectTheme(theme.name) },
                        onRemove: theme.origin == .builtIn ? nil : { model.removeTheme(theme.name) })
                    // Like the system's buttons: in the Tab loop when keyboard navigation is on,
                    // so opening the pane does not put a ring on the first card.
                    .focusable(interactions: .activate)
                    .focusEffectDisabled()
                    .focused($focusedCard, equals: theme.name)
                    .onKeyPress(.space) {
                        model.selectTheme(theme.name)
                        return .handled
                    }
                }
                ThemeImportCard {
                    Task { await model.importThemeWithPanel(panels) }
                }
            }
            .frame(width: 616, alignment: .leading)

            Button {
                Task { await model.exportThemeWithPanel(panels) }
            } label: {
                Text("Export this theme")
                    .font(Typography.callout)
                    .foregroundStyle(Palette.textAccent)
                    .frame(height: Metrics.scaled(16))
            }
            .buttonStyle(.plain)
        }
    }
}

/// One theme's card: the preview (112×68) and, 6 below, the name row.
/// Unselected: 1 pt border/strong, the name in Body text/secondary; under the
/// pointer the border is text/tertiary. Selected: 2 pt accent/default, the name
/// in Body Medium text/primary, then a 12 pt check in text/accent. An imported
/// theme has a 12 pt x after the name: always when unselected, under the
/// pointer when selected. The preview's border is in the card's own theme
/// colours (the Figma preview frames carry that theme's mode). With keyboard
/// focus the preview has a ring (Figma "Focus ring"): 2 pt accent/default
/// drawn inside a rectangle 3 pt larger than the preview on every side,
/// radius 9, over whichever border the card has.
struct ThemeCard: View {
    /// The focus ring's geometry around the 112×68 preview.
    enum FocusRing {
        /// How far the ring's outer edge stands outside the preview.
        static let outset: CGFloat = 3
        /// The ring's width, drawn inside its rectangle.
        static let width: CGFloat = 2
        /// The ring's corner radius.
        static let cornerRadius: CGFloat = 9
    }

    /// The theme.
    let theme: Theme
    /// The window's appearance.
    let appearance: ReadingAppearance
    /// Whether it is the active theme.
    let isSelected: Bool
    /// Whether the card has keyboard focus (it then shows the focus ring).
    var isFocused: Bool = false
    /// Applies the theme.
    let onSelect: () -> Void
    /// Removes the theme; `nil` for a built-in.
    let onRemove: (() -> Void)?

    /// Preview and name row.
    var body: some View {
        HoverReader { hovering in
            VStack(alignment: .leading, spacing: 6) {
                ThemePreview(set: theme.set(for: appearance), border: border(hovering: hovering))
                    .overlay {
                        if isFocused {
                            RoundedRectangle(cornerRadius: FocusRing.cornerRadius, style: .continuous)
                                .strokeBorder(Palette.accent, lineWidth: FocusRing.width)
                                .padding(-FocusRing.outset)
                                .allowsHitTesting(false)
                        }
                    }
                HStack(spacing: 4) {
                    Text(theme.name)
                        .font(isSelected ? Typography.bodyMedium : Typography.body)
                        .foregroundStyle(isSelected ? Palette.textPrimary : Palette.textSecondary)
                        .lineLimit(1)
                    if isSelected {
                        IconView(.check, size: Metrics.scaled(12), color: Palette.textAccent)
                            .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                    }
                    if let onRemove, !isSelected || hovering {
                        Button(action: onRemove) {
                            IconView(.x, size: Metrics.scaled(12), color: Palette.textTertiary)
                                .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                                // A 24 pt target; the layout frame stays 12 pt.
                                .contentShape(Rectangle().inset(by: -6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(theme.name)")
                    }
                }
                .frame(height: Metrics.scaled(18))
            }
            .frame(width: ThemePreview.size.width, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
        }
        // One button: the remove button shows only on hover, so it is an action.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction(.default, onSelect)
        .modifier(RemoveThemeAction(onRemove: onRemove))
    }

    /// The preview's border in a state.
    ///
    /// - Parameter hovering: Whether the pointer is over the card.
    /// - Returns: Colour and width.
    private func border(hovering: Bool) -> ThemePreview.Border {
        let set: ColorSet = theme.set(for: appearance)
        if isSelected {
            return ThemePreview.Border(color: ActiveTheme.color(in: set, .accentDefault), width: 2)
        }
        return ThemePreview.Border(
            color: ActiveTheme.color(in: set, hovering ? .textTertiary : .borderStrong), width: 1)
    }
}

/// A theme's miniature window (Figma "Preview"): 112×68, radius 8, bg/surface
/// with a 30 wide bg/sidebar strip; bars 48×5 text/primary at 40,14, 60×4 and
/// 36×4 text/tertiary at 40,26 and 40,36 (radius 2); a 22×10 accent/default
/// block at 40,48 (radius 3); the border drawn inside.
struct ThemePreview: View {
    /// A border's colour and width.
    struct Border {
        /// The colour.
        let color: Color
        /// The width, drawn inside.
        let width: CGFloat
    }

    /// The preview's size.
    static let size: CGSize = CGSize(width: 112, height: 68)

    /// The colours to draw with.
    let set: ColorSet
    /// The border.
    let border: Border

    /// The miniature.
    var body: some View {
        let shape: RoundedRectangle = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(color(.bgSurface))
            Rectangle().fill(color(.bgSidebar)).frame(width: 30, height: Self.size.height)
            bar(width: 48, height: 5, y: 14, radius: 2, token: .textPrimary)
            bar(width: 60, height: 4, y: 26, radius: 2, token: .textTertiary)
            bar(width: 36, height: 4, y: 36, radius: 2, token: .textTertiary)
            bar(width: 22, height: 10, y: 48, radius: 3, token: .accentDefault)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(border.color, lineWidth: border.width))
        .accessibilityHidden(true)
    }

    /// One bar at x 40.
    ///
    /// - Parameters:
    ///   - width: Its width.
    ///   - height: Its height.
    ///   - y: Its top.
    ///   - radius: Its corner radius.
    ///   - token: Its colour.
    /// - Returns: The bar.
    private func bar(width: CGFloat, height: CGFloat, y: CGFloat, radius: CGFloat, token: ThemeToken) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(color(token))
            .frame(width: width, height: height)
            .offset(x: 40, y: y)
    }

    /// A colour of this set.
    ///
    /// - Parameter token: The token.
    /// - Returns: The colour.
    private func color(_ token: ThemeToken) -> Color {
        ActiveTheme.color(in: set, token)
    }
}

/// The last card, "Import…": 112×68, 1 pt dashed border/strong (dash 4, gap
/// 3), radius 8, a centred 16 pt plus in text/secondary; the label (Body,
/// text/secondary) 6 below. Opens the open panel.
struct ThemeImportCard: View {
    /// Opens the panel.
    let onImport: () -> Void

    /// Dashed box and label.
    var body: some View {
        Button(action: onImport) {
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Palette.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: ThemePreview.size.width, height: ThemePreview.size.height)
                    .overlay(IconView(.plus, size: Metrics.scaled(16), color: Palette.textSecondary).frame(width: Metrics.scaled(16), height: Metrics.scaled(16)))
                Text("Import…")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(height: Metrics.scaled(18))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Adds the "Remove" accessibility action to a theme card that can be removed.
private struct RemoveThemeAction: ViewModifier {
    /// Removes the theme; `nil` for a built-in, which gets no action.
    let onRemove: (() -> Void)?

    /// The card with its action.
    ///
    /// - Parameter content: The card.
    /// - Returns: The card, with "Remove" when it can be removed.
    func body(content: Content) -> some View {
        if let onRemove {
            content.accessibilityAction(named: "Remove", onRemove)
        } else {
            content
        }
    }
}
