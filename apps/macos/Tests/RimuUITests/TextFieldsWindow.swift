import AppKit
import SwiftUI
import XCTest

/// A dialog in a window far outside every display, for typing into its text fields.
@MainActor
final class TextFieldsWindow {
    /// The window.
    private let window: NSWindow

    /// Show a dialog and let it settle.
    ///
    /// - Parameter dialog: The dialog.
    init(_ dialog: some View) async throws {
        window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 900, height: 592), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: dialog.frame(width: 900, height: 592))
        window.orderFrontRegardless()
        try await Self.settle()
    }

    /// Close the window.
    func close() {
        window.close()
    }

    /// What the fields show, from the top.
    var texts: [String] {
        fields.map(\.stringValue)
    }

    /// The text fields, from the top.
    private var fields: [NSTextField] {
        /// The editable fields in a view.
        func find(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + view.subviews.flatMap(find(in:))
        }
        return window.contentView.map(find(in:))?.sorted {
            $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY
        } ?? []
    }

    /// Type into the field with the keyboard, at its cursor.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - place: The field to click first, which selects its text; `nil` stays in the one with the keyboard.
    func type(_ text: String, into place: Int? = nil) async throws {
        if let place {
            fields[place].selectText(nil)
            try await Self.settle()
        }
        try XCTUnwrap(window.firstResponder as? NSTextView)
            .insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Self.settle()
    }

    /// Wait until SwiftUI has shown the last change.
    private static func settle() async throws {
        try await Task.sleep(for: .milliseconds(120))
    }
}
