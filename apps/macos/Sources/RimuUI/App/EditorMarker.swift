import AppKit
import SwiftUI

/// Marks the part of a window that a draft is written in, so that it can be
/// told which draft a text with the keyboard belongs to: the model may be
/// about another conversation already while the text of the one before still
/// has it. Put it in the `.background` of the editor.
struct EditorMarker: NSViewRepresentable {
    /// The draft's `ComposeModel.id`.
    let editor: UUID

    /// Create the mark.
    ///
    /// - Parameter context: Unused.
    /// - Returns: An empty view as large as the editor.
    func makeNSView(context: Context) -> EditorMarkerView {
        EditorMarkerView(editor: editor)
    }

    /// Mark another draft, whose texts replace those of the one before in the same update.
    ///
    /// - Parameters:
    ///   - view: The mark.
    ///   - context: Unused.
    func updateNSView(_ view: EditorMarkerView, context: Context) {
        view.editor = editor
    }
}

/// The view of an `EditorMarker`.
final class EditorMarkerView: NSView {
    /// The marks of all windows.
    private static let marks: NSHashTable<EditorMarkerView> = .weakObjects()
    /// The draft's `ComposeModel.id`.
    var editor: UUID

    /// Create a mark.
    ///
    /// - Parameter editor: The draft's `ComposeModel.id`.
    init(editor: UUID) {
        self.editor = editor
        super.init(frame: .zero)
        Self.marks.add(self)
    }

    /// Not used: marks are made in code.
    ///
    /// - Parameter coder: Unused.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not made from a nib")
    }

    /// The draft that a text belongs to.
    ///
    /// - Parameters:
    ///   - text: A text with the keyboard, which may be the window's field editor.
    ///   - window: Its window.
    /// - Returns: The `ComposeModel.id` of the mark around it; `nil` for a text of something else.
    static func editor(of text: NSTextView, in window: NSWindow) -> UUID? {
        // The field editor has the place of the field it edits, a text in a scroll view that of its visible part.
        let field: NSView? = text.isFieldEditor ? text.delegate as? NSView : text.enclosingScrollView
        let view: NSView = field ?? text
        let frame: NSRect = view.convert(view.bounds, to: nil)
        let center: NSPoint = NSPoint(x: frame.midX, y: frame.midY)
        return marks.allObjects.first { mark in
            mark.window === window && mark.convert(mark.bounds, to: nil).contains(center)
        }?.editor
    }
}
