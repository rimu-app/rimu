import AppKit

/// Places the native window buttons (close, minimise, zoom) where the Figma
/// frames draw them: centred on a 52 pt title row, 12 pt lights 8 pt apart.
///
/// The buttons stay native (hover glyphs, full screen); only their frames
/// move. AppKit lays the title bar out again on resize, key changes,
/// full-screen transitions and a light/dark change, so the placement is
/// re-applied after each. Because not every such pass has a notification
/// (a light/dark change moved the buttons back until the window was next
/// resized or activated), the buttons and their container also report
/// their own frame changes, and any move away from the design's place is
/// undone at once.
@MainActor
final class TrafficLights {
    /// Centre-to-centre distance: a 12 pt light plus an 8 pt gap.
    static let spacing: CGFloat = 20

    /// The x of the first light's centre from the window's left edge.
    let firstCentreX: CGFloat
    /// The y of the lights' centre from the window's top edge.
    let centreY: CGFloat
    /// The window.
    private weak var window: NSWindow?
    /// Notification observers to remove on detach.
    private var observers: [NSObjectProtocol] = []
    /// Watches the window's light or dark appearance.
    private var appearanceObservation: NSKeyValueObservation?

    /// Create a placement.
    ///
    /// - Parameters:
    ///   - firstCentreX: The first light's centre from the left edge.
    ///   - centreY: The lights' centre from the top edge.
    init(firstCentreX: CGFloat, centreY: CGFloat) {
        self.firstCentreX = firstCentreX
        self.centreY = centreY
    }

    /// The main window: lights at x = 20 (8 inset + 12), centred at y = 26.
    static func mainWindow() -> TrafficLights {
        TrafficLights(firstCentreX: 26, centreY: 26)
    }

    /// The compose window: first light at x = 18, centred at y = 26.
    static func composeWindow() -> TrafficLights {
        TrafficLights(firstCentreX: 24, centreY: 26)
    }

    /// Start placing a window's buttons (once per window).
    ///
    /// - Parameter window: The window, or `nil` when the view left it.
    func attach(to window: NSWindow?) {
        guard let window, window !== self.window else {
            return
        }
        detach()
        self.window = window
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSWindow.didExitFullScreenNotification, NSWindow.didChangeScreenNotification,
        ]
        for name in names {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.applySoon() }
                }
            )
        }
        appearanceObservation = window.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.applySoon() }
        }
        apply()
        observeFrames(in: window)
        applySoon()
    }

    /// Stop observing.
    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        appearanceObservation?.invalidate()
        appearanceObservation = nil
    }

    /// Re-apply the placement whenever AppKit moves a button, the title bar
    /// or its container. `apply` only writes frames that differ, so its own
    /// changes settle after one more notification.
    ///
    /// - Parameter window: The window.
    private func observeFrames(in window: NSWindow) {
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons: [NSView] = kinds.compactMap { window.standardWindowButton($0) }
        let titlebar: NSView? = buttons.first?.superview
        let views: [NSView] = buttons + [titlebar, titlebar?.superview].compactMap { $0 }
        for view in views {
            view.postsFrameChangedNotifications = true
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification, object: view, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                }
            )
        }
    }

    /// Apply now and again after AppKit's own layout pass.
    private func applySoon() {
        apply()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    /// Grow the title bar container to the 52 pt row and move the buttons.
    /// Does nothing in full screen, where AppKit shows its own title bar.
    func apply() {
        guard let window, !window.styleMask.contains(.fullScreen) else {
            return
        }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons: [NSButton] = kinds.compactMap { window.standardWindowButton($0) }
        guard let titlebar = buttons.first?.superview, let container = titlebar.superview else {
            return
        }
        let rowHeight: CGFloat = centreY * 2
        let containerFrame: NSRect = NSRect(
            x: 0,
            y: window.frame.height - rowHeight,
            width: window.frame.width,
            height: rowHeight
        )
        if container.frame != containerFrame {
            container.frame = containerFrame
        }
        let origins: [CGPoint] = Self.buttonOrigins(
            buttonSizes: buttons.map(\.frame.size),
            titlebarHeight: titlebar.bounds.height,
            isFlipped: titlebar.isFlipped,
            firstCentreX: firstCentreX,
            centreY: centreY
        )
        for (button, origin) in zip(buttons, origins) where button.frame.origin != origin {
            button.setFrameOrigin(origin)
        }
    }

    /// The frame origins that centre each button on its light position.
    ///
    /// - Parameters:
    ///   - buttonSizes: The buttons' sizes, in order close, minimise, zoom.
    ///   - titlebarHeight: The height of the buttons' superview.
    ///   - isFlipped: Whether that superview's y axis points down.
    ///   - firstCentreX: The first centre's x.
    ///   - centreY: The centres' y from the top.
    /// - Returns: One origin per button.
    static func buttonOrigins(
        buttonSizes: [CGSize],
        titlebarHeight: CGFloat,
        isFlipped: Bool,
        firstCentreX: CGFloat,
        centreY: CGFloat
    ) -> [CGPoint] {
        buttonSizes.enumerated().map { index, size in
            let centreX: CGFloat = firstCentreX + CGFloat(index) * spacing
            let yFromTop: CGFloat = centreY - size.height / 2
            let y: CGFloat = isFlipped ? yFromTop : titlebarHeight - yFromTop - size.height
            return CGPoint(x: (centreX - size.width / 2).rounded(), y: y.rounded())
        }
    }
}
