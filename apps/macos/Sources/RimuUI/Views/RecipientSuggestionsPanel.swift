import AppKit
import SwiftUI

/// Shows the "Recipient suggestions" popover (`RecipientSuggestionsView`)
/// for an address input in a window of its own, a child of the input's
/// window: under the input, left-aligned, 4 below (`PopoverPlacement`). A
/// view drawn inside the window was cut off at the window's edge (a small
/// compose window) or at the reading pane's (the quick reply); a child
/// window reaches past both. The panel never takes the keyboard, so typing,
/// the arrows, Return, Tab and Esc keep going to the input.
@MainActor
final class RecipientSuggestionsPanelController {
    /// Transparent room around the card for its shadow (the Popover shadow
    /// reaches 28 below and 16 at the other sides).
    static let shadowMargin: NSEdgeInsets = NSEdgeInsets(top: 20, left: 32, bottom: 44, right: 32)
    /// The distance between the input and the card.
    static let gap: CGFloat = 4

    /// The panel, once it has been shown.
    private(set) var panel: NSPanel?
    /// The card's frame on the screen while it shows.
    private(set) var cardFrame: CGRect?
    /// The screen area the card may use for a window; tests replace it.
    var visibleFrame: @MainActor (NSWindow) -> CGRect = { window in
        (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
    }

    /// Whether the card is showing.
    var isShowing: Bool {
        cardFrame != nil
    }

    /// Show the suggestions under an input, or move and resize them.
    ///
    /// - Parameters:
    ///   - anchor: The input's view; it must be in a window.
    ///   - suggester: The suggestions.
    ///   - onPick: Accepts the suggestion at a position.
    func show(under anchor: NSView, suggester: RecipientSuggester, onPick: @escaping @MainActor (Int) -> Void) {
        guard let parent: NSWindow = anchor.window else {
            hide()
            return
        }
        let rows: Int = min(suggester.suggestions.count, Int(RecipientSuggester.limit))
        let anchorFrame: CGRect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let placement: PopoverPlacement = PopoverPlacement.place(
            anchor: anchorFrame,
            size: CGSize(width: RecipientSuggestionsView.width, height: RecipientSuggestionsView.height(rows: rows)),
            within: visibleFrame(parent), gap: Self.gap, minimumHeight: RecipientSuggestionsView.height(rows: 1))
        let margin: NSEdgeInsets = Self.shadowMargin
        let content: AnyView = AnyView(
            RecipientSuggestionsView(suggester: suggester, height: placement.frame.height, onPick: onPick)
                .padding(EdgeInsets(top: margin.top, leading: margin.left, bottom: margin.bottom, trailing: margin.right))
                .tint(Palette.accent))
        let panel: NSPanel = self.panel ?? Self.makePanel()
        self.panel = panel
        if let hosting = panel.contentView as? FirstMouseHostingView {
            hosting.rootView = content
        } else {
            panel.contentView = FirstMouseHostingView(rootView: content)
        }
        panel.appearance = parent.effectiveAppearance
        panel.setFrame(
            CGRect(
                x: placement.frame.minX - margin.left, y: placement.frame.minY - margin.bottom,
                width: placement.frame.width + margin.left + margin.right,
                height: placement.frame.height + margin.top + margin.bottom),
            display: true)
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            // A child window shows with its parent and moves with it.
            parent.addChildWindow(panel, ordered: .above)
        }
        cardFrame = placement.frame
    }

    /// Take the suggestions off the screen.
    func hide() {
        cardFrame = nil
        guard let panel else {
            return
        }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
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

/// A hosting view whose rows take the first click although its window is
/// never the key window.
final class FirstMouseHostingView: NSHostingView<AnyView> {
    /// Accept a click that arrives while the window is not key.
    ///
    /// - Parameter event: The mouse-down.
    /// - Returns: Always `true`.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// Placed behind an address input (`.background`): shows the recipient
/// suggestions under it in a child window while `isShowing`, and keeps them
/// there when the input moves (chips wrap, the window resizes, the pane scrolls).
struct RecipientSuggestionsAnchor: NSViewRepresentable {
    /// The suggestions.
    let suggester: RecipientSuggester
    /// Whether the suggestions are for this input and not empty.
    let isShowing: Bool
    /// The number of suggestions (a change resizes the panel).
    let rowCount: Int
    /// Accepts the suggestion at a position.
    let onPick: @MainActor (Int) -> Void

    /// Create the anchor view.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The view.
    func makeNSView(context: Context) -> AnchorView {
        AnchorView()
    }

    /// Pass the current state on and refresh the panel, now and once more
    /// after the layout pass that follows a change.
    ///
    /// - Parameters:
    ///   - view: The anchor view.
    ///   - context: Unused.
    func updateNSView(_ view: AnchorView, context: Context) {
        view.suggester = suggester
        view.isShowing = isShowing
        view.onPick = onPick
        view.refresh()
        DispatchQueue.main.async { [weak view] in
            view?.refresh()
        }
    }

    /// Hide the panel with the input.
    ///
    /// - Parameters:
    ///   - view: The anchor view.
    ///   - coordinator: Unused.
    static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
        view.isShowing = false
        view.refresh()
    }

    /// The invisible view the panel hangs under.
    final class AnchorView: NSView {
        /// Shows the panel.
        let controller: RecipientSuggestionsPanelController = RecipientSuggestionsPanelController()
        /// The suggestions.
        var suggester: RecipientSuggester?
        /// Whether the suggestions should show.
        var isShowing: Bool = false
        /// Accepts the suggestion at a position.
        var onPick: (@MainActor (Int) -> Void)?

        /// Show, move or hide the panel for the current state. The panel
        /// hides while the input is scrolled out of sight.
        func refresh() {
            guard isShowing, window != nil, !visibleRect.isEmpty, let suggester, let onPick else {
                controller.hide()
                return
            }
            controller.show(under: self, suggester: suggester, onPick: onPick)
        }

        /// Never take clicks meant for the input.
        ///
        /// - Parameter point: The point.
        /// - Returns: Always `nil`.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        /// Watch the new window for resizes and any scrolling in it.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(surroundingsChanged(_:)), name: NSWindow.didResizeNotification, object: window)
                NotificationCenter.default.addObserver(
                    self, selector: #selector(surroundingsChanged(_:)), name: NSView.boundsDidChangeNotification, object: nil)
            }
            refresh()
        }

        /// Follow the input when the layout moves it.
        ///
        /// - Parameter newOrigin: The new origin.
        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            refreshIfShowing()
        }

        /// Follow the input when the layout resizes it.
        ///
        /// - Parameter newSize: The new size.
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            refreshIfShowing()
        }

        /// The window was resized or something scrolled.
        ///
        /// - Parameter notification: The notification.
        @objc private func surroundingsChanged(_ notification: Notification) {
            if let scrolled = notification.object as? NSView, scrolled.window !== window {
                return
            }
            refreshIfShowing()
        }

        /// Move the panel if it is (or should be) showing.
        private func refreshIfShowing() {
            if isShowing || controller.isShowing {
                refresh()
            }
        }
    }
}
