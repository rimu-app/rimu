import AppKit
import SwiftUI

/// Shows a `TextMenuCard` for a control in a window of its own, a child of
/// the control's window, as `RecipientSuggestionsPanelController` does for
/// suggestions: 4 from the control, left edges aligned, below it where the
/// menu fits inside the window and above it otherwise (the attachment chips
/// sit at the window's lower edge). For controls that are not part of a
/// SwiftUI view tree with a menu layer of its own: the size pop-up inside
/// the message text and on an attachment chip.
///
/// While the menu is open the arrows, Return and Esc go to it; a click
/// outside closes it, and a click on its own control only closes it. It
/// also closes when the window moves, resizes, closes or stops being the
/// key window. One menu is open at a time.
@MainActor
@Observable
final class TextMenuPanel {
    /// The app's menu panel.
    static let shared: TextMenuPanel = TextMenuPanel()

    /// The distance between the control and the card.
    static let gap: CGFloat = 4

    /// What an open menu shows.
    struct Menu {
        /// Identifies the control that opened it.
        let opener: String
        /// The lines.
        let rows: [TextMenuRow]
        /// The card's width.
        let width: CGFloat
        /// What VoiceOver names the menu.
        let name: String
        /// Whether the card opens above its control where it fits there
        /// (a control at the foot of a window, whose menu would cover the
        /// bar under it); otherwise it opens under the control when it fits.
        var opensAbove: Bool = false
        /// Whether what the menu was opened for is still there. When it is
        /// not, choosing a line does nothing, and `closeIfOutdated` closes the menu.
        var isCurrent: @MainActor () -> Bool = { true }
        /// Called with the chosen line's id, after the menu closed.
        let onChoose: @MainActor (String) -> Void
    }

    /// The open menu, if any.
    private(set) var menu: Menu?
    /// The highlighted line of the open menu.
    private(set) var highlighted: String?
    /// The card's frame on the screen while it shows.
    @ObservationIgnored private(set) var cardFrame: CGRect?
    /// The panel, once it has been shown.
    @ObservationIgnored private(set) var panel: NSPanel?
    /// The opening control's frame on the screen.
    @ObservationIgnored private var openerFrame: CGRect = .zero
    /// The window the menu belongs to.
    @ObservationIgnored private weak var parent: NSWindow?
    /// The key and click monitors while a menu is open.
    @ObservationIgnored private var monitors: [Any] = []
    /// The window notifications watched while a menu is open.
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// The control whose menu is open, if any.
    var opener: String? {
        menu?.opener
    }

    /// Open a control's menu, or close it when it is the open one.
    ///
    /// - Parameters:
    ///   - menu: The menu.
    ///   - highlighted: The line highlighted at first (the current choice).
    ///   - anchor: The control's view; it must be in a window.
    func toggle(_ menu: Menu, highlighted: String?, anchor: NSView) {
        if self.menu?.opener == menu.opener {
            close()
            return
        }
        guard let parent = anchor.window else {
            close()
            return
        }
        let anchorFrame: CGRect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let size: CGSize = CGSize(width: menu.width, height: TextMenuCard.height(of: menu.rows))
        let screen: CGRect = (parent.screen ?? NSScreen.main)?.visibleFrame ?? parent.frame
        let inside: CGRect = parent.frame.intersection(screen)
        let placement: PopoverPlacement = PopoverPlacement.place(
            anchor: anchorFrame, size: size, within: inside.isEmpty ? parent.frame : inside, gap: Self.gap,
            minimumHeight: size.height)
        let bounds: CGRect = inside.isEmpty ? parent.frame : inside
        let above: CGRect = CGRect(
            x: placement.frame.minX, y: anchorFrame.maxY + Self.gap, width: placement.frame.width, height: placement.frame.height)
        let frame: CGRect = menu.opensAbove && above.maxY <= bounds.maxY ? above : placement.frame
        show(menu, highlighted: highlighted, in: parent, opener: anchorFrame, frame: frame)
    }

    /// Open a right-click menu at the pointer, leftwards or upwards where it
    /// would leave the window; another open menu closes.
    ///
    /// - Parameters:
    ///   - menu: The menu.
    ///   - point: The pointer in the window, from the top left.
    ///   - window: The window; without one nothing opens.
    func open(_ menu: Menu, at point: CGPoint, in window: NSWindow?) {
        guard let window, let content = window.contentView else {
            close()
            return
        }
        let size: CGSize = CGSize(width: menu.width, height: TextMenuCard.height(of: menu.rows))
        let corner: CGPoint = RowMenu.origin(click: point, size: size, in: content.bounds.size)
        let bottomLeft: CGPoint = window.convertPoint(
            toScreen: CGPoint(x: corner.x, y: content.bounds.height - corner.y - size.height))
        // No control: every click outside the card goes on to what it hits.
        show(menu, highlighted: nil, in: window, opener: .null, frame: CGRect(origin: bottomLeft, size: size))
    }

    /// Put a menu on the screen.
    ///
    /// - Parameters:
    ///   - menu: The menu.
    ///   - highlighted: The line highlighted at first.
    ///   - parent: Its window.
    ///   - opener: The frame of the control it belongs to, on the screen.
    ///   - frame: The card's frame on the screen.
    private func show(_ menu: Menu, highlighted: String?, in parent: NSWindow, opener: CGRect, frame: CGRect) {
        close()
        self.menu = menu
        self.highlighted = highlighted
        self.parent = parent
        openerFrame = opener
        cardFrame = frame

        let margin: NSEdgeInsets = RecipientSuggestionsPanelController.shadowMargin
        let panel: NSPanel = self.panel ?? Self.makePanel()
        self.panel = panel
        let content: AnyView = AnyView(
            TextMenuPanelContent(panel: self)
                .padding(EdgeInsets(top: margin.top, leading: margin.left, bottom: margin.bottom, trailing: margin.right))
                .tint(Palette.accent))
        if let hosting = panel.contentView as? FirstMouseHostingView {
            hosting.rootView = content
        } else {
            panel.contentView = FirstMouseHostingView(rootView: content)
        }
        panel.appearance = parent.effectiveAppearance
        panel.setFrame(
            CGRect(
                x: frame.minX - margin.left, y: frame.minY - margin.bottom,
                width: frame.width + margin.left + margin.right,
                height: frame.height + margin.top + margin.bottom),
            display: true)
        parent.addChildWindow(panel, ordered: .above)
        watch(parent)
    }

    /// Close the open menu, if any.
    func close() {
        guard menu != nil else {
            return
        }
        menu = nil
        highlighted = nil
        cardFrame = nil
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
        monitors = []
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        parent = nil
    }

    /// Highlight a line (the pointer is over it).
    ///
    /// - Parameter id: The line.
    func highlight(_ id: String) {
        highlighted = id
    }

    /// Choose a line: the menu closes, then the choice is reported, if the menu is still current.
    ///
    /// - Parameter id: The line.
    func choose(_ id: String) {
        guard let menu, menu.rows.contains(where: { $0.id == id && $0.isChoosable }) else {
            return
        }
        let isCurrent: Bool = menu.isCurrent()
        close()
        if isCurrent {
            menu.onChoose(id)
        }
    }

    /// Close the open menu when what it was opened for is not there any more.
    func closeIfOutdated() {
        if let menu, !menu.isCurrent() {
            close()
        }
    }

    /// Handle a key while the menu is open.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the menu takes every one of these keys.
    func handle(_ key: PaletteKey) -> Bool {
        guard let menu else {
            return false
        }
        let items: [String] = menu.rows.filter(\.isChoosable).map(\.id)
        switch key {
        case .up, .down:
            guard !items.isEmpty else {
                return true
            }
            let step: Int = key == .up ? -1 : 1
            if let current = highlighted.flatMap({ items.firstIndex(of: $0) }) {
                highlighted = items[min(max(current + step, 0), items.count - 1)]
            } else {
                highlighted = key == .up ? items.last : items.first
            }
        case .run:
            if let highlighted {
                choose(highlighted)
            }
        case .close:
            close()
        }
        return true
    }

    /// Watch the keys, the clicks and the window while a menu is open.
    ///
    /// - Parameter parent: The menu's window.
    private func watch(_ parent: NSWindow) {
        let keys: Any? = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // AppKit calls local monitors on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event: NSEvent = event
            let handled: Bool = MainActor.assumeIsolated {
                guard let self, let window = self.parent, event.window === window,
                    let key = PaletteKey.from(keyCode: event.keyCode)
                else {
                    return false
                }
                if event.isARepeat, !key.repeatsWhileHeld {
                    return true
                }
                return self.handle(key)
            }
            return handled ? nil : event
        }
        let clicks: Any? = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            nonisolated(unsafe) let event: NSEvent = event
            let swallowed: Bool = MainActor.assumeIsolated {
                guard let self, self.menu != nil, event.window !== self.panel else {
                    return false
                }
                let point: CGPoint? = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) }
                let onOpener: Bool = point.map { self.openerFrame.contains($0) } ?? false
                self.close()
                // A click on the menu's own control closes the menu and does nothing else.
                return onOpener
            }
            return swallowed ? nil : event
        }
        monitors = [keys, clicks].compactMap { $0 }
        let names: [Notification.Name] = [
            NSWindow.willCloseNotification, NSWindow.didResignKeyNotification, NSWindow.didResizeNotification,
            NSWindow.didMoveNotification,
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.close()
                }
            }
        }
    }

    /// A borderless, transparent panel that never becomes the key window.
    ///
    /// - Returns: The panel.
    private static func makePanel() -> NSPanel {
        let panel: NSPanel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The card draws the Figma shadow itself.
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        return panel
    }
}

/// The open menu's card, following the panel's highlight.
private struct TextMenuPanelContent: View {
    /// The panel.
    let panel: TextMenuPanel

    /// The card, or nothing once the menu closed.
    var body: some View {
        if let menu = panel.menu {
            TextMenuCard(
                rows: menu.rows, highlighted: panel.highlighted, width: menu.width, name: menu.name,
                onHover: { panel.highlight($0) },
                onChoose: { panel.choose($0) })
        }
    }
}
