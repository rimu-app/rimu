import AppKit
import SwiftUI

/// Gives keyboard focus to the text field it is attached to, through AppKit.
///
/// SwiftUI's `@FocusState` cannot take the keyboard away from an AppKit view
/// that holds it, such as the message web view after a message was opened,
/// so `/` did nothing once a message was on screen. This asks the window
/// directly: put it in the `.background` of a `TextField` and bump `token`.
struct TextFieldFocuser: NSViewRepresentable {
    /// Focus the field each time this value changes.
    let token: Int

    /// Create the invisible probe.
    ///
    /// - Parameter context: Holds the last seen token.
    /// - Returns: An empty view placed next to the text field.
    func makeNSView(context: Context) -> NSView {
        context.coordinator.token = token
        return NSView()
    }

    /// Focus the neighbouring text field when the token changed.
    ///
    /// - Parameters:
    ///   - view: The probe.
    ///   - context: Holds the last seen token.
    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.token != token else {
            return
        }
        context.coordinator.token = token
        // After the current update, when the view tree is settled.
        DispatchQueue.main.async {
            guard let window: NSWindow = view.window, let field: NSTextField = TextFieldFocuser.nearestTextField(to: view) else {
                return
            }
            window.makeFirstResponder(field)
        }
    }

    /// Remembers the token already acted on.
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// The last token seen.
    final class Coordinator {
        /// The token already acted on.
        var token: Int = 0
    }

    /// The text field closest to a view in the view tree.
    ///
    /// - Parameter view: The starting view.
    /// - Returns: The first text field found in the smallest enclosing
    ///   ancestor that contains one, or `nil`.
    static func nearestTextField(to view: NSView) -> NSTextField? {
        var ancestor: NSView? = view.superview
        while let current = ancestor {
            if let field: NSTextField = firstTextField(in: current) {
                return field
            }
            ancestor = current.superview
        }
        return nil
    }

    /// The first editable text field below a view, depth first.
    ///
    /// - Parameter view: The root to search.
    /// - Returns: The field, or `nil`.
    private static func firstTextField(in view: NSView) -> NSTextField? {
        if let field: NSTextField = view as? NSTextField, field.isEditable {
            return field
        }
        for child: NSView in view.subviews {
            if let found: NSTextField = firstTextField(in: child) {
                return found
            }
        }
        return nil
    }
}
