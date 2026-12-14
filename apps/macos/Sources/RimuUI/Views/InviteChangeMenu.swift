import SwiftUI

/// The menu behind an answered invitation card's "Change" link (Figma "33 ·
/// Calendar invites"): the app's pop-up menu card (`PopUpMenu`: bg/elevated,
/// 1 pt border/subtle, radius 8, padding 4, the Popover shadow) 228 wide,
/// with Accept, Maybe and Decline in rows 28 high, the first highlighted.
/// The arrows move the highlight, Return chooses, Esc or a click outside it
/// (and outside the link) closes it.
struct InviteChangeMenu: View {
    /// The menu's width.
    static var width: CGFloat { Metrics.scaled(228) }

    /// The link's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// Closes the menu.
    let onClose: @MainActor () -> Void
    /// Called with the answer chosen.
    let onChoose: (InviteAnswer) -> Void

    /// The highlighted row.
    @State private var highlighted: Int = 0
    /// The keys while the menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Closes the menu on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()

    /// The answers, in the menu's order.
    private let answers: [InviteAnswer] = InviteAnswer.allCases

    /// The menu.
    var body: some View {
        PopUpMenu(
            rows: answers.map { GeneralMenuRow(title: InviteText.button($0), dotIndex: nil, isCurrent: false) },
            highlighted: highlighted, width: Self.width, accessibilityName: InviteText.change,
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
        if answers.indices.contains(index) {
            onChoose(answers[index])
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
            highlighted = min(answers.count - 1, highlighted + 1)
        case .run:
            choose(highlighted)
        case .close:
            onClose()
        }
        return true
    }
}
