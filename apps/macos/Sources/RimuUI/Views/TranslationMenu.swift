import SwiftUI

/// The translation part of a note that shares the remote content note's
/// line (Figma "Message notes, one line", 462:54648), after that note's
/// links: a 1 by 16 divider (border/subtle), an 8 pt gap, a 14 pt globe
/// (text/tertiary), the summary when the state has one (Callout,
/// text/secondary, after a 4 pt gap), the state's one link as a ghost
/// button, then the chevron (16 pt, text/accent, in 24 by 28) that opens
/// the menu 4 below it, right-aligned with it. A state with neither link
/// nor chevron ends 6 pt before the note's padding.
struct TranslationSegment: View {
    /// What the note says and offers.
    let note: TranslationNote
    /// Whether the summary shows; a line too narrow for it leaves it out.
    var showsSummary: Bool = true
    /// Whether the menu is open.
    let showsMenu: Bool
    /// Opens or closes the menu (a click on the chevron).
    let onMenu: () -> Void
    /// Closes the menu (Esc, a click away, a chosen row).
    let onCloseMenu: @MainActor () -> Void
    /// Called with the link or menu row the user chose.
    let onAction: (TranslationAction) -> Void

    /// The chevron's frame (global), for the menu's outside clicks.
    @State private var chevronFrame: CGRect = .zero

    /// The segment.
    var body: some View {
        HStack(spacing: 4) {
            Rectangle()
                .fill(Palette.borderSubtle)
                .frame(width: 1, height: Metrics.scaled(16))
            Color.clear.frame(width: 8, height: 1)
            IconView(.globe, size: Metrics.scaled(14), color: Palette.textTertiary)
                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
            if showsSummary, let summary = note.compactSummary {
                Color.clear.frame(width: 4, height: 1)
                Text(summary)
                    .font(Typography.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(height: Metrics.scaled(16))
            }
            ForEach(note.compactLinks, id: \.self) { link in
                RemoteContentLink(title: link.title) { onAction(link.action) }
            }
            if !note.menuLinks.isEmpty {
                chevron
            } else if note.compactLinks.isEmpty {
                Color.clear.frame(width: 6, height: 1)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// The chevron and, while open, its menu.
    private var chevron: some View {
        TranslationMenuButton(isOpen: showsMenu, action: onMenu)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { chevronFrame = $0 }
            .overlay(alignment: .topTrailing) {
                if showsMenu {
                    TranslationMenu(links: note.menuLinks, anchor: chevronFrame, onClose: onCloseMenu) { action in
                        onCloseMenu()
                        onAction(action)
                    }
                    .fixedSize()
                    .offset(y: chevronFrame.height + 4)
                }
            }
    }
}

/// The chevron of the translation segment: a 16 pt chevron (text/accent)
/// in 24 by 28, radius 6, bg/hover under the pointer or while its menu is
/// open.
struct TranslationMenuButton: View {
    /// Whether the menu is open.
    let isOpen: Bool
    /// Opens or closes the menu.
    let action: () -> Void

    /// Whether the pointer is over the button.
    @State private var hovering: Bool = false

    /// The button.
    var body: some View {
        Button(action: action) {
            IconView(.chevronDown, size: Metrics.scaled(16), color: Palette.textAccent)
                .frame(width: Metrics.scaled(24), height: Metrics.scaled(28))
                .background(
                    hovering || isOpen ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("More translation options")
        .menuOpenerAccessibility(isOpen: isOpen)
    }
}

/// The menu behind the translation segment's chevron (Figma 462:54648): a
/// pop-up menu 190 wide with "Always translate French" and "Never translate
/// French", the first row highlighted. The arrows move the highlight,
/// Return chooses, Esc or a click outside it (and outside the chevron)
/// closes it.
struct TranslationMenu: View {
    /// The menu's width.
    static var width: CGFloat { Metrics.scaled(190) }

    /// The rows.
    let links: [TranslationLink]
    /// The chevron's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// Closes the menu.
    let onClose: @MainActor () -> Void
    /// Called with the row the user chose.
    let onChoose: (TranslationAction) -> Void

    /// The highlighted row.
    @State private var highlighted: Int = 0
    /// The keys while the menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Closes the menu on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()

    /// The menu.
    var body: some View {
        PopUpMenu(
            rows: links.map { GeneralMenuRow(title: $0.title, dotIndex: nil, isCurrent: false) },
            highlighted: highlighted, width: Self.width, accessibilityName: "Translation options",
            onHover: { highlighted = $0 },
            onChoose: { choose($0) }
        )
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
            clicks.insideFrames = [frame, anchor]
        }
        .background(WindowReader { window in
            keys.window = window
            clicks.window = window
        })
        .onAppear {
            keys.start { key in handle(key) }
            clicks.start { onClose() }
        }
        .onDisappear {
            keys.stop()
            clicks.stop()
        }
    }

    /// Choose a row.
    ///
    /// - Parameter index: The row; one outside the menu is ignored.
    private func choose(_ index: Int) {
        if links.indices.contains(index) {
            onChoose(links[index].action)
        }
    }

    /// Move the highlight, choose or close.
    ///
    /// - Parameter key: The key pressed.
    /// - Returns: Whether the menu used it (always: it owns its keys).
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            highlighted = max(0, highlighted - 1)
        case .down:
            highlighted = min(links.count - 1, highlighted + 1)
        case .run:
            choose(highlighted)
        case .close:
            onClose()
        }
        return true
    }
}
