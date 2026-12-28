import AppKit
import SwiftUI

/// What the mouse does to a recipient.
@MainActor
struct RecipientMouseActions {
    /// It was clicked.
    let click: (RecipientClick) -> Void
    /// It is dragged: where in it the pointer took it, and the pointer in
    /// the window, from the top left. Returns `false` when it cannot be.
    let beginDrag: (CGSize, CGPoint) -> Bool
    /// The pointer moved with it.
    let drag: (CGPoint) -> Void
    /// It was let go of, with the pointer in the window, from the top left.
    let drop: (CGPoint) -> Void
    /// It went away while it was dragged.
    let cancel: () -> Void
    /// It was right-clicked: the view, and the pointer in the window, from the top left.
    let openMenu: (NSView, CGPoint) -> Void
}

/// Takes the mouse over a recipient: clicks with their modifier keys,
/// dragging and the right click. An AppKit view, because these windows move
/// when their background is dragged, which only an AppKit view can refuse.
struct RecipientMouseArea: NSViewRepresentable {
    /// What the mouse does.
    let actions: RecipientMouseActions
    /// The width at the right end left to the remove button.
    let buttonWidth: CGFloat

    /// Create the view.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The view.
    func makeNSView(context: Context) -> RecipientMouseView {
        let view: RecipientMouseView = RecipientMouseView()
        updateNSView(view, context: context)
        return view
    }

    /// Keep the actions current: a recipient's position changes with the list.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - context: Unused.
    func updateNSView(_ view: RecipientMouseView, context: Context) {
        view.actions = actions
        view.buttonWidth = buttonWidth
    }
}

/// The view over a recipient that takes the mouse.
final class RecipientMouseView: NSView {
    /// How far the pointer moves before a press is a drag.
    static let threshold: CGFloat = 4

    /// What the mouse does.
    var actions: RecipientMouseActions?
    /// The width at the right end left to the remove button.
    var buttonWidth: CGFloat = 0
    /// Where the mouse went down, in the window; `nil` once the press was used up.
    private var pressed: CGPoint?
    /// Whether the recipient is being dragged.
    private var isDragging: Bool = false

    /// The window stays where it is while a recipient is dragged.
    override var mouseDownCanMoveWindow: Bool { false }
    /// From the top left, as SwiftUI counts.
    override var isFlipped: Bool { true }

    /// Everything but the remove button.
    ///
    /// - Parameter point: The point, in the superview's coordinates.
    /// - Returns: The view, or `nil` outside it and over the button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local: NSPoint = convert(point, from: superview)
        return bounds.contains(local) && local.x < bounds.maxX - buttonWidth ? self : nil
    }

    /// Remember where the press began.
    ///
    /// - Parameter event: The event.
    override func mouseDown(with event: NSEvent) {
        pressed = event.locationInWindow
    }

    /// Begin to drag once the pointer moved far enough, then follow it.
    ///
    /// - Parameter event: The event.
    override func mouseDragged(with event: NSEvent) {
        let location: CGPoint = event.locationInWindow
        if isDragging {
            actions?.drag(Self.fromTop(location, in: window))
            return
        }
        guard let start = pressed, hypot(location.x - start.x, location.y - start.y) >= Self.threshold else {
            return
        }
        pressed = nil
        let inside: CGPoint = convert(start, from: nil)
        isDragging =
            actions?.beginDrag(CGSize(width: inside.x, height: inside.y), Self.fromTop(location, in: window)) ?? false
    }

    /// Drop what was dragged where the button is let go of; a press that did not move is a click.
    ///
    /// - Parameter event: The event.
    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            actions?.drop(Self.fromTop(event.locationInWindow, in: window))
        } else if pressed != nil {
            actions?.click(RecipientClick.from(event.modifierFlags))
        }
        pressed = nil
    }

    /// Open the menu.
    ///
    /// - Parameter event: The event.
    override func rightMouseDown(with event: NSEvent) {
        actions?.openMenu(self, Self.fromTop(event.locationInWindow, in: window))
    }

    /// A recipient that leaves the window takes its drag along.
    ///
    /// - Parameter newWindow: The window it goes to, if any.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, isDragging {
            isDragging = false
            actions?.cancel()
        }
    }

    /// A point of a window as SwiftUI's global coordinates have it.
    ///
    /// - Parameters:
    ///   - point: The point, from the bottom left.
    ///   - window: The window.
    /// - Returns: The point from the top left.
    static func fromTop(_ point: CGPoint, in window: NSWindow?) -> CGPoint {
        CGPoint(x: point.x, y: (window?.contentView?.bounds.height ?? 0) - point.y)
    }

    /// Whether a mouse event is on a recipient.
    ///
    /// - Parameter event: The event.
    /// - Returns: `true` over one, its remove button left out.
    static func isHit(by event: NSEvent) -> Bool {
        guard let content = event.window?.contentView else {
            return false
        }
        let point: NSPoint = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        return content.hitTest(point) is RecipientMouseView
    }
}
