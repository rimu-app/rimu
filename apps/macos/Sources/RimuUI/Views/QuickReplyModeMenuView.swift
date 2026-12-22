import SwiftUI

/// The quick reply's "Mode menu" (Figma 173:22400): 200 wide, radius 10,
/// bg/elevated, a 1 pt border/subtle, the Popover shadow, padding 6. One row
/// per mode (padding 6/8/6/10, 8 apart, radius 8): its 16 pt icon
/// (text/primary), the label (Body, filling) and its keycap (r, a, f). The
/// current mode is filled bg/selected; the pointer's or the arrows' row
/// bg/hover. Up/Down move, Return or a click chooses, Esc or a click outside
/// closes.
struct QuickReplyModeMenuView: View {
    /// The main window model.
    let model: AppModel
    /// The quick reply.
    let quick: QuickReplyModel
    /// The menu.
    let menu: QuickReplyModeMenu
    /// The mode button's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// Arrows, Return and Esc while the menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Closes the menu on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()

    /// The menu's width.
    static var width: CGFloat { Metrics.scaled(200) }

    /// The popover card.
    var body: some View {
        VStack(spacing: 0) {
            ForEach(QuickReplyMode.allCases, id: \.self) { mode in
                row(mode)
            }
        }
        .padding(6)
        .frame(width: Self.width)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
            clicks.insideFrames = [frame, anchor]
        }
        .background(WindowReader { window in
            keys.window = window
            clicks.window = window
        })
        .onAppear {
            keys.start { key in handle(key) }
            clicks.start { [quick] in quick.closeModeMenu() }
        }
        .onDisappear {
            keys.stop()
            clicks.stop()
        }
        .menuAccessibility(label: "Mode")
    }

    /// One mode's row.
    ///
    /// - Parameter mode: The mode.
    /// - Returns: The row as a button.
    private func row(_ mode: QuickReplyMode) -> some View {
        Button {
            // Taken at the click: Esc may close the box before the task runs.
            let press: QuickReplyPress = quick.press
            Task { await model.chooseQuickReplyMode(mode, of: press) }
        } label: {
            HStack(spacing: 8) {
                IconView(QuickReplyRecipientsRow.icon(for: mode), color: Palette.textPrimary)
                Text(mode.label)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: Metrics.scaled(18), alignment: .leading)
                Keycap(text: mode.key(in: model.keymap.preset))
            }
            .padding(.top, 6)
            .padding(.bottom, 6)
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .background(fill(menu.fill(of: mode)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                quick.highlightMode(mode)
            }
        }
        .menuItemAccessibility(
            title: mode.label, trailing: MenuAccessibility.spokenKey(mode.key(in: model.keymap.preset)),
            selected: mode == menu.highlighted, checked: mode == menu.current, focusOnOpen: mode == menu.highlighted)
    }

    /// The colour of a row fill.
    ///
    /// - Parameter fill: The fill.
    /// - Returns: bg/selected, bg/hover or clear.
    private func fill(_ fill: QuickReplyModeMenu.RowFill) -> Color {
        switch fill {
        case .selected:
            return Palette.selected
        case .hover:
            return Palette.hover
        case .none:
            return Color.clear
        }
    }

    /// Handle a menu key.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the menu takes every one of these keys.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            quick.moveModeHighlight(by: -1)
        case .down:
            quick.moveModeHighlight(by: 1)
        case .run:
            // Return chooses the row highlighted now.
            let press: QuickReplyPress = quick.press
            let mode: QuickReplyMode? = quick.modeMenu?.highlighted
            Task { await model.chooseQuickReplyMode(mode, of: press) }
        case .close:
            quick.closeModeMenu()
        }
        return true
    }
}
