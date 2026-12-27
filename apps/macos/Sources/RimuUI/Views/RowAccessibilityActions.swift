import AppKit
import RimuCore
import SwiftUI

/// Gives a list row its accessibility actions: the default action opens it
/// as a click does, named actions carry out the row menu's file and flag
/// items on that row, "Expand" or "Collapse" a conversation of several
/// messages (whose state is the row's value), and Show Menu opens the row
/// menu over the row. Nothing is drawn and no click or key changes.
struct RowAccessibilityActions: ViewModifier {
    /// The main window model.
    let model: AppModel
    /// The row.
    let subject: RowMenuSubject
    /// Whether the conversation is expanded, or `nil` for a row without children.
    var isExpanded: Bool?
    /// What a plain click on the row does.
    let onActivate: () -> Void

    /// Where the row is in its window, for the menus an action opens.
    @State private var anchor: RowAnchor = RowAnchor()

    /// The row with its actions.
    ///
    /// - Parameter content: The row.
    /// - Returns: The row with an invisible anchor behind it and its actions.
    func body(content: Content) -> some View {
        let items: [RowMenuItem] = model.rowAccessibilityActions(for: subject)
        let model: AppModel = self.model
        let subject: RowMenuSubject = self.subject
        let anchor: RowAnchor = self.anchor
        return content
            .background(RowAnchorView(anchor: anchor))
            .accessibilityValue(RowAccessibility.expansionValue(isExpanded) ?? "")
            .accessibilityAction { onActivate() }
            .accessibilityActions {
                if let isExpanded, case .conversation(let id) = subject {
                    Button(isExpanded ? "Collapse" : "Expand") {
                        model.startTogglingThread(id)
                    }
                }
                ForEach(items, id: \.self) { item in
                    Button(item.title) {
                        model.startRowAccessibilityAction(item, on: subject, at: anchor.menuPoint)
                    }
                }
            }
            .accessibilityAction(.showMenu) {
                model.openRowMenu(subject, at: anchor.menuPoint)
            }
    }
}

extension View {
    /// Give a list row its accessibility actions (`RowAccessibilityActions`).
    ///
    /// - Parameters:
    ///   - model: The main window model.
    ///   - subject: The row.
    ///   - isExpanded: Whether the conversation is expanded, or `nil` for a row without children.
    ///   - onActivate: What a plain click on the row does.
    /// - Returns: The row.
    func rowAccessibilityActions(
        model: AppModel, subject: RowMenuSubject, isExpanded: Bool? = nil, onActivate: @escaping () -> Void
    ) -> some View {
        modifier(RowAccessibilityActions(model: model, subject: subject, isExpanded: isExpanded, onActivate: onActivate))
    }
}

/// Holds the invisible view behind a row, so an action can find where the
/// row is when it runs. Not observed: the row is never redrawn for it.
@MainActor
final class RowAnchor {
    /// The view behind the row, while it is on screen.
    weak var view: NSView?

    /// Where a menu opened from the row goes: 16 in from its leading edge,
    /// at its middle, in the window's coordinates (top-left origin), as a
    /// right-click there would put it.
    var menuPoint: CGPoint {
        guard let view, let content = view.window?.contentView else {
            return .zero
        }
        let frame: CGRect = view.convert(view.bounds, to: nil)
        return Self.menuPoint(rowInWindow: frame, contentHeight: content.bounds.height)
    }

    /// Where a menu opened by a click on the view goes: 4 under its bottom
    /// leading corner, in the window's coordinates (top-left origin).
    var belowPoint: CGPoint {
        guard let view, let content = view.window?.contentView else {
            return .zero
        }
        let frame: CGRect = view.convert(view.bounds, to: nil)
        return CGPoint(x: frame.minX, y: content.bounds.height - frame.minY + 4)
    }

    /// The menu point for a row's frame.
    ///
    /// - Parameters:
    ///   - rowInWindow: The row's frame in window coordinates (bottom-left origin).
    ///   - contentHeight: The window content view's height.
    /// - Returns: The point, top-left origin.
    nonisolated static func menuPoint(rowInWindow: CGRect, contentHeight: CGFloat) -> CGPoint {
        CGPoint(x: rowInWindow.minX + 16, y: contentHeight - rowInWindow.midY)
    }
}

/// Lays a row's anchor view behind the row.
struct RowAnchorView: NSViewRepresentable {
    /// The row's anchor.
    let anchor: RowAnchor

    /// Create the view and hand it to the anchor.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The view.
    func makeNSView(context: Context) -> AnchorNSView {
        let view: AnchorNSView = AnchorNSView()
        anchor.view = view
        return view
    }

    /// Keep the anchor pointing at the view.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - context: Unused.
    func updateNSView(_ view: AnchorNSView, context: Context) {
        anchor.view = view
    }

    /// An empty view that takes no clicks and is not read by VoiceOver.
    final class AnchorNSView: NSView {
        /// Never the target of a click.
        ///
        /// - Parameter point: The point tested.
        /// - Returns: `nil`.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        /// Not an accessibility element.
        ///
        /// - Returns: `false`.
        override func isAccessibilityElement() -> Bool {
            false
        }
    }
}
