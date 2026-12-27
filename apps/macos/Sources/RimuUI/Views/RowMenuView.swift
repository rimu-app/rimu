import SwiftUI

/// The message list's right-click menu (Figma "Menu" in "Message list,
/// menu" 337:41567), drawn over the main window: 228 wide, bg/elevated, a
/// 1 pt border/subtle, radius 8, the Popover shadow, padding 4 inside the
/// border; items 28 high, radius 5, padding 5/8, 6 apart: the title (Body,
/// text/primary) and the key's keycap at the right; bg/hover on the
/// highlighted item; a disabled item at 45%; groups parted by a 1 pt
/// border/subtle line with 4 above and below and 8 at the sides; the reason
/// for disabled items in Caption, text/secondary (`RowMenuReason`). It opens
/// at the click, leftwards or upwards where it would leave the window.
/// Up/Down move, Return or a click chooses, Esc or a click outside closes.
struct RowMenuView: View {
    /// The main window model.
    let model: AppModel
    /// The open menu.
    let menu: RowMenuState
    /// Arrows, Return and Esc while the menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// The click-outside area and the menu card.
    var body: some View {
        GeometryReader { proxy in
            let frame: CGRect = proxy.frame(in: .global)
            let origin: CGPoint = RowMenu.origin(
                click: CGPoint(x: menu.point.x - frame.minX, y: menu.point.y - frame.minY),
                size: RowMenu.size(of: menu.entries, scale: Metrics.factor), in: frame.size)
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeRowMenu() }
                card
                    .offset(x: origin.x, y: origin.y)
            }
        }
        .background(WindowReader { keys.window = $0 })
        .onAppear { keys.start { key in handle(key) } }
        .onDisappear { keys.stop() }
    }

    /// The menu card.
    private var card: some View {
        VStack(spacing: 0) {
            ForEach(Array(menu.entries.enumerated()), id: \.offset) { index, entry in
                switch entry {
                case .item(let item, let enabled):
                    row(item, enabled: enabled, index: index)
                case .separator:
                    Rectangle()
                        .fill(Palette.borderSubtle)
                        .frame(height: 1)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                        .accessibilityHidden(true)
                case .reason(let text):
                    reason(text)
                }
            }
        }
        .padding(RowMenu.padding)
        .frame(width: RowMenu.width(scale: Metrics.factor))
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        // One layer, so the shadow falls around the card only.
        .compositingGroup()
        .popoverShadow()
        .menuAccessibility(label: "Menu")
    }

    /// The line VoiceOver focus moves to when the menu opens: the
    /// highlighted one, else the first item.
    private var openingFocus: Int? {
        menu.highlighted
            ?? menu.entries.firstIndex { entry in
                switch entry {
                case .item: return true
                case .separator, .reason: return false
                }
            }
    }

    /// The words under disabled items; VoiceOver reads them as text.
    ///
    /// - Parameter text: The words.
    /// - Returns: The line.
    private func reason(_ text: String) -> some View {
        let scale: CGFloat = Metrics.factor
        return Text(text)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.textSecondary)
            .lineSpacing(RowMenuReason.lineSpacing(scale: scale))
            // The lines are drawn a fraction of a point higher than counted: never cut the last one.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, RowMenuReason.side)
            .padding(.top, RowMenuReason.top)
            .padding(.bottom, RowMenuReason.bottom)
            .frame(height: RowMenuReason.height(of: text, scale: scale))
    }

    /// One item.
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - enabled: Whether it can be chosen.
    ///   - index: Its line in the menu.
    /// - Returns: The row.
    private func row(_ item: RowMenuItem, enabled: Bool, index: Int) -> some View {
        let key: String? = item.key(in: model.keymap.preset)
        return Button {
            // Taken at the click: another tab may come forward before the task runs.
            let press: RowMenuPress? = model.rowMenuPress(item)
            model.startRowMenu(press)
        } label: {
            HStack(spacing: 6) {
                Text(item.title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: Metrics.scaled(18), alignment: .leading)
                if let key {
                    Keycap(text: key)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: RowMenu.rowHeight(scale: Metrics.factor))
            .background(
                menu.highlighted == index ? Palette.hover : Color.clear,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .onHover { inside in
            if inside {
                model.highlightRowMenu(index)
            }
        }
        .menuItemAccessibility(
            title: item.title, trailing: key.map(MenuAccessibility.spokenKey), selected: menu.highlighted == index,
            focusOnOpen: index == openingFocus)
    }

    /// Handle a menu key.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the menu takes every one of these keys.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            model.moveRowMenuHighlight(by: -1)
        case .down:
            model.moveRowMenuHighlight(by: 1)
        case .run:
            let press: RowMenuPress? = model.highlightedRowMenuPress()
            model.startRowMenu(press)
        case .close:
            model.closeRowMenu()
        }
        return true
    }
}

/// The 2 pt accent ring on the row the open menu is for (Figma "Menu target
/// ring"): inside the row's bounds, with the row's radius (8 in the list, 6
/// in the sidebar).
struct RowMenuRing: ViewModifier {
    /// Whether the ring shows.
    let isShown: Bool
    /// The row's corner radius.
    var cornerRadius: CGFloat = 8

    /// The row, ringed while its menu is open.
    ///
    /// - Parameter content: The row.
    /// - Returns: The row with the ring over it.
    func body(content: Content) -> some View {
        content.overlay {
            if isShown {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Palette.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }
}
