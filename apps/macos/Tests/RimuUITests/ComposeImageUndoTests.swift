import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// Undoing the insertion of an inline image takes the image out of the
/// draft's attachments together with its reference, and redo puts both back.
@MainActor
final class ComposeImageUndoTests: XCTestCase {
    /// The editor wired to a compose model the way the compose window does it.
    struct Host: View {
        /// The draft's model.
        let model: ComposeModel

        /// The editor.
        var body: some View {
            MarkdownEditor(
                text: model.draft.markdown,
                focusAtStart: false,
                insertion: model.pendingInsertion,
                onInsertionHandled: { model.insertionHandled() },
                onPasteImage: { model.addInlineImage($0) },
                onInlineImagesUndo: { cids, present in model.setInlineImages(cids: cids, present: present) },
                onChange: { model.setMarkdown($0) }
            )
            .frame(width: 400, height: 300)
        }
    }

    /// The windows opened by the test, closed afterwards.
    private var windows: [NSWindow] = []

    /// Close the test's windows.
    override func tearDown() async throws {
        for window in windows {
            window.close()
        }
        windows = []
    }

    /// A compose model on sample data with an empty draft.
    ///
    /// - Returns: The model.
    private func composeModel() throws -> ComposeModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        return ComposeModel(
            draft: ComposeDraft(accountID: 1), accounts: try service.accounts(), initialFocus: .body, service: service,
            previewDebounce: .zero, autosaveDelay: .seconds(3600))
    }

    /// Host an editor for a model in a window.
    ///
    /// - Parameter model: The compose model.
    /// - Returns: The editor's text view.
    private func editor(_ model: ComposeModel) throws -> MarkdownEditor.MarkdownTextView {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(model: model))
        window.layoutIfNeeded()
        windows.append(window)
        Self.spin()
        return try XCTUnwrap(Self.first(MarkdownEditor.MarkdownTextView.self, in: window.contentView))
    }

    /// A small image file.
    ///
    /// - Parameter name: The file name.
    /// - Returns: The file.
    private func image(_ name: String) -> IncomingFile {
        IncomingFile(filename: name, mime: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]))
    }

    /// The image button's path: undo removes the reference and the
    /// attachment, redo brings both back, and the typing around the image
    /// is undone on its own.
    func testUndoOfAnInsertedImageRemovesItsAttachment() throws {
        let model: ComposeModel = try composeModel()
        let textView: MarkdownEditor.MarkdownTextView = try editor(model)
        textView.insertText("Hello ", replacementRange: textView.selectedRange())
        Self.spin()

        model.insertInlineImage(image("Fjord.png"))
        Self.spin()
        let attachment: ComposeAttachment = try XCTUnwrap(model.draft.attachments.first)
        // A new image starts at Best fit.
        let reference: String = InlineImages.reference(name: "Fjord", cid: try XCTUnwrap(attachment.inlineCid)) + "{width=fit}"
        XCTAssertEqual(textView.string, "Hello " + reference)
        XCTAssertEqual(model.draft.markdown, "Hello " + reference)

        textView.insertText(" bye", replacementRange: textView.selectedRange())
        Self.spin()

        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "Hello " + reference, "the later typing is its own undo step")
        XCTAssertEqual(model.draft.attachments, [attachment])

        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "Hello ", "the earlier typing stays")
        XCTAssertEqual(model.draft.markdown, "Hello ")
        XCTAssertEqual(model.draft.attachments, [], "the image leaves with its reference")

        textView.undoManager?.redo()
        XCTAssertEqual(textView.string, "Hello " + reference)
        XCTAssertEqual(model.draft.attachments, [attachment], "redo brings the same image back")

        textView.undoManager?.undo()
        XCTAssertEqual(model.draft.attachments, [])
        XCTAssertEqual(textView.string, "Hello ")
    }

    /// A pasted image is undone the same way, and a file attached beside it stays.
    func testUndoOfAPastedImageKeepsOtherAttachments() throws {
        let model: ComposeModel = try composeModel()
        let textView: MarkdownEditor.MarkdownTextView = try editor(model)
        model.attach([IncomingFile(filename: "Report.pdf", mime: "application/pdf", data: Data("%PDF".utf8))])

        let markdown: String = try XCTUnwrap(textView.onPasteImage?(image("Pasted image.png")))
        textView.insertMarkdown(markdown)
        Self.spin()
        XCTAssertEqual(model.draft.attachments.map(\.filename), ["Report.pdf", "Pasted image.png"])

        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(model.draft.attachments.map(\.filename), ["Report.pdf"])
    }

    /// Removing an image with its x rewrites the text from outside the
    /// editor: the undo steps made before it are forgotten, so Undo neither
    /// fails on a range of the old text nor brings the image back.
    func testUndoAfterAnImageWasRemovedByHandDoesNothing() throws {
        let model: ComposeModel = try composeModel()
        let textView: MarkdownEditor.MarkdownTextView = try editor(model)
        model.insertInlineImage(image("Fjord.png"))
        Self.spin()
        let attachment: ComposeAttachment = try XCTUnwrap(model.draft.attachments.first)

        model.removeAttachment(attachment.id)
        Self.spin()
        XCTAssertEqual(textView.string, "")
        XCTAssertFalse(textView.undoManager?.canUndo ?? true)
        textView.undoManager?.undo()
        textView.undoManager?.redo()
        Self.spin()
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(model.draft.attachments, [])
    }

    /// Let queued main-thread work and SwiftUI updates run.
    private static func spin() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    /// The first subview of a type, depth first.
    ///
    /// - Parameters:
    ///   - type: The view type.
    ///   - view: The root.
    /// - Returns: The view, or `nil`.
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
