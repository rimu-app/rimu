import AppKit
import RimuCore
import SwiftUI

/// Finds the list row under a right-click (or a Control-click). SwiftUI has
/// no right-click gesture besides the system context menu, so the list
/// watches the window's mouse-downs itself: every row lays an invisible
/// marker view behind it, and a click inside the list's area is matched
/// against the markers' frames. A click on a row is taken (nothing else
/// sees it); any other right-click only reports a miss and goes on.
/// `Subject` says which row was clicked.
@MainActor
final class RowRightClicks<Subject> {
    /// The list's area: clicks outside it are misses.
    weak var area: NSView?
    /// Called for a right-click on a row, with the click in the window's
    /// coordinates (top-left origin) and the window's size.
    var onRow: (@MainActor (Subject, CGPoint, CGSize) -> Void)?
    /// Called for a right-click anywhere else in the window.
    var onMiss: (@MainActor () -> Void)?
    /// The rows' marker views (held weakly: a row that scrolls away drops out).
    private let markers: NSHashTable<MarkerView> = NSHashTable.weakObjects()
    /// The installed monitor.
    private var monitor: Any?

    /// Register a row's marker.
    ///
    /// - Parameter marker: The marker view.
    func add(_ marker: MarkerView) {
        markers.add(marker)
    }

    /// Where the rows are now, in the window's coordinates (top-left origin).
    ///
    /// - Parameter key: Names a row to include by its subject; `nil` leaves it out.
    /// - Returns: The frames by name, and the part of the window their scroll view shows.
    func frames<Key: Hashable>(_ key: (Subject) -> Key?) -> (rows: [Key: CGRect], visible: CGRect) {
        var rows: [Key: CGRect] = [:]
        var visible: CGRect = .zero
        for marker in markers.allObjects {
            guard let subject = marker.subject, let name = key(subject), let content = marker.window?.contentView else {
                continue
            }
            /// A view's frame, measured from the window's top.
            func frame(of view: NSView) -> CGRect {
                let frame: CGRect = view.convert(view.bounds, to: nil)
                return CGRect(x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width, height: frame.height)
            }
            rows[name] = frame(of: marker)
            visible = frame(of: marker.enclosingScrollView?.contentView ?? content)
        }
        return (rows, visible)
    }

    /// Start watching the window's mouse-downs.
    func start() {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            // AppKit calls local monitors on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event: NSEvent = event
            let taken: Bool = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return taken ? nil : event
        }
    }

    /// Stop watching.
    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    /// Whether a mouse-down asks for the context menu: the right button, or
    /// the left one with Control held.
    ///
    /// - Parameters:
    ///   - type: The event's type.
    ///   - modifiers: The modifier keys held.
    /// - Returns: `true` for a context click.
    static func isContextClick(type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) -> Bool {
        type == .rightMouseDown || (type == .leftMouseDown && modifiers.contains(.control))
    }

    /// Match a mouse-down against the rows.
    ///
    /// - Parameter event: The mouse-down.
    /// - Returns: `true` when it was a context click on a row (the event is taken).
    private func handle(_ event: NSEvent) -> Bool {
        guard Self.isContextClick(type: event.type, modifiers: event.modifierFlags), let area, let window = area.window,
            event.window === window, let content = window.contentView
        else {
            return false
        }
        let location: CGPoint = event.locationInWindow
        guard area.convert(area.bounds, to: nil).contains(location),
            let marker = markers.allObjects.first(where: { marker in
                marker.window === window && marker.convert(marker.bounds, to: nil).contains(location)
            }), let subject = marker.subject
        else {
            onMiss?()
            return false
        }
        let point: CGPoint = CGPoint(x: location.x, y: content.bounds.height - location.y)
        onRow?(subject, point, content.bounds.size)
        return true
    }

    /// The invisible view behind a row; it takes no clicks itself.
    final class MarkerView: NSView {
        /// The row it marks.
        var subject: Subject?

        /// Never the target of a click: the row's own gestures keep working.
        ///
        /// - Parameter point: The point tested.
        /// - Returns: `nil`.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    /// The invisible view behind the list; the monitor runs while it is in a window.
    final class AreaView: NSView {
        /// The clicks it belongs to.
        weak var clicks: RowRightClicks?

        /// Never the target of a click.
        ///
        /// - Parameter point: The point tested.
        /// - Returns: `nil`.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        /// Start with a window, stop without one.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            MainActor.assumeIsolated {
                if window == nil {
                    clicks?.stop()
                } else {
                    clicks?.start()
                }
            }
        }
    }
}

/// Lays the list's area view behind the list.
struct RowRightClickArea<Subject>: NSViewRepresentable {
    /// The list's right-click finder.
    let clicks: RowRightClicks<Subject>

    /// Create the area view.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The view.
    func makeNSView(context: Context) -> RowRightClicks<Subject>.AreaView {
        let view: RowRightClicks<Subject>.AreaView = RowRightClicks<Subject>.AreaView()
        view.clicks = clicks
        clicks.area = view
        return view
    }

    /// Nothing to update.
    ///
    /// - Parameters:
    ///   - view: The area view.
    ///   - context: Unused.
    func updateNSView(_ view: RowRightClicks<Subject>.AreaView, context: Context) {}
}

/// Lays a row's marker view behind the row.
struct RowRightClickMarker<Subject>: NSViewRepresentable {
    /// The list's right-click finder.
    let clicks: RowRightClicks<Subject>
    /// The row.
    let subject: Subject

    /// Create and register the marker.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The view.
    func makeNSView(context: Context) -> RowRightClicks<Subject>.MarkerView {
        let view: RowRightClicks<Subject>.MarkerView = RowRightClicks<Subject>.MarkerView()
        view.subject = subject
        clicks.add(view)
        return view
    }

    /// Keep the row current (lazy stacks reuse views).
    ///
    /// - Parameters:
    ///   - view: The marker.
    ///   - context: Unused.
    func updateNSView(_ view: RowRightClicks<Subject>.MarkerView, context: Context) {
        view.subject = subject
    }
}

extension View {
    /// Make a list row answer right-clicks with the list's menu, and ring
    /// it while its menu is open.
    ///
    /// - Parameters:
    ///   - subject: The row.
    ///   - clicks: The list's right-click finder.
    ///   - ringed: Whether the open menu is for this row.
    ///   - cornerRadius: The row's corner radius (8 in the list, 6 in the sidebar).
    /// - Returns: The row.
    func rowMenu<Subject>(
        _ subject: Subject, clicks: RowRightClicks<Subject>, ringed: Bool, cornerRadius: CGFloat = 8
    ) -> some View {
        background(RowRightClickMarker(clicks: clicks, subject: subject))
            .modifier(RowMenuRing(isShown: ringed, cornerRadius: cornerRadius))
    }
}
