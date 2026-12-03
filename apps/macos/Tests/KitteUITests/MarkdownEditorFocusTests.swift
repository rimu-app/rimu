import AppKit
import SwiftUI
import XCTest

@testable import KitteUI

/// The Markdown editor takes the keyboard when its focus token changes
/// (Tab out of the quick reply's address input).
@MainActor
final class MarkdownEditorFocusTests: XCTestCase {
    /// Holds the token the hosted editor reads.
    @Observable
    final class Focus {
        /// The editor's focus token.
        var token: Int = 0
    }

    /// A text field (standing for the address input) above the editor.
    struct Host: View {
        /// The token source.
        let focus: Focus
        /// The field's text.
        @State private var address: String = ""

        /// The field and the editor.
        var body: some View {
            VStack {
                TextField("", text: $address)
                MarkdownEditor(text: "Hello", focusAtStart: false, focusToken: focus.token, onChange: { _ in })
            }
            .frame(width: 300, height: 200)
        }
    }

    /// A changed token moves the keyboard from the text field to the editor;
    /// an unchanged one leaves it alone.
    func testChangedTokenTakesTheKeyboard() throws {
        let focus: Focus = Focus()
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(focus: focus))
        window.layoutIfNeeded()
        Self.spin()
        let field: NSTextField = try XCTUnwrap(Self.first(NSTextField.self, in: window.contentView))
        XCTAssertTrue(window.makeFirstResponder(field))
        Self.spin()
        XCTAssertFalse(window.firstResponder is MarkdownEditor.MarkdownTextView, "the field keeps the keyboard")

        focus.token += 1
        Self.spin()
        XCTAssertTrue(window.firstResponder is MarkdownEditor.MarkdownTextView)
        window.close()
    }

    /// Let SwiftUI update and the main queue run.
    private static func spin() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    /// The first view of a type in a view tree.
    ///
    /// - Parameters:
    ///   - type: The view type.
    ///   - view: The root.
    /// - Returns: The view, or `nil` when there is none.
    private static func first<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else {
            return nil
        }
        if let match = view as? T {
            return match
        }
        for subview in view.subviews {
            if let match = first(type, in: subview) {
                return match
            }
        }
        return nil
    }
}
