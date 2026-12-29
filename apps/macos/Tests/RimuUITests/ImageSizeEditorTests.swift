import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// The image chips inside the message text, the edit that writes a width,
/// and the image size menu.
@MainActor
final class ImageSizeEditorTests: XCTestCase {
    /// The editor wired to a compose model the way the compose window does it.
    struct Host: View {
        /// The draft's model.
        let model: ComposeModel
        /// Whether the editor knows the draft's images (it then shows size pop-ups).
        var knowsImages: Bool = true

        /// The editor.
        var body: some View {
            var inlineImage: (@MainActor (String) -> InlineImageToken?)?
            if knowsImages {
                inlineImage = { (cid: String) -> InlineImageToken? in model.inlineImageToken(cid: cid) }
            }
            return MarkdownEditor(
                text: model.draft.markdown,
                focusAtStart: false,
                insertion: model.nextInsertion,
                onInsertionHandled: { model.insertionHandled($0) },
                imageSizeRequest: model.imageSizeRequest,
                inlineImage: inlineImage,
                onPasteImage: { model.addInlineImage($0) },
                onInlineImagesUndo: { cids, present in model.setInlineImages(cids: cids, present: present) },
                onChange: { model.setMarkdown($0) }
            )
            .frame(width: 700, height: 300)
        }
    }

    /// The windows opened by the test, closed afterwards.
    private var windows: [NSWindow] = []

    /// Close the test's windows and any open menu.
    override func tearDown() async throws {
        TextMenuPanel.shared.close()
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

    /// A view that counts from its top edge, as a hosting view does, and may
    /// have subviews added, which a hosting view may not.
    private final class TopDownView: NSView {
        override var isFlipped: Bool { true }
    }

    /// Open a window for buttons of AppKit.
    ///
    /// - Returns: The window; its content view is empty and counts from the top.
    private func buttonWindow() -> NSWindow {
        let window: NSWindow = window(EmptyView())
        window.contentView = TopDownView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
        return window
    }

    /// Host a view in a window.
    ///
    /// - Parameter view: The view.
    /// - Returns: The window.
    private func window<Content: View>(_ view: Content) -> NSWindow {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
        windows.append(window)
        Self.spin()
        return window
    }

    /// Host an editor for a model in a window.
    ///
    /// - Parameters:
    ///   - model: The compose model.
    ///   - knowsImages: Whether the editor knows the draft's images.
    /// - Returns: The editor's text view.
    private func editor(_ model: ComposeModel, knowsImages: Bool = true) throws -> MarkdownEditor.MarkdownTextView {
        let window: NSWindow = window(Host(model: model, knowsImages: knowsImages))
        return try XCTUnwrap(Self.first(MarkdownEditor.MarkdownTextView.self, in: window.contentView))
    }

    /// An image file 1480 pixels wide.
    ///
    /// - Returns: The file.
    private func image() throws -> IncomingFile {
        IncomingFile(filename: "Fjord.png", mime: "image/png", data: try InlineImageSizeTests.png(width: 1480))
    }

    /// An inserted image's reference is shown as a chip: the reference has
    /// no glyphs, its line is high enough for the chip, and the chip sits
    /// where the reference started. The draft keeps the plain Markdown.
    func testAReferenceIsShownAsAChip() throws {
        let model: ComposeModel = try composeModel()
        let textView: MarkdownEditor.MarkdownTextView = try editor(model)
        XCTAssertEqual(textView.imageTokenViews.count, 0)
        textView.insertText("Hello ", replacementRange: textView.selectedRange())
        model.insertInlineImage(try image())
        Self.spin()

        let cid: String = try XCTUnwrap(model.draft.attachments.first?.inlineCid)
        let reference: String = InlineImages.reference(name: "Fjord", cid: cid) + "{width=fit}"
        XCTAssertEqual(model.draft.markdown, "Hello " + reference)
        XCTAssertEqual(textView.string, "Hello " + reference)
        XCTAssertEqual(textView.imageTokenViews.count, 1)
        let chip: ImageTokenView = try XCTUnwrap(textView.imageTokenViews.first)
        let shown: ImageTokenReference = try XCTUnwrap(chip.reference)
        XCTAssertEqual(shown.range, NSRange(location: 6, length: (reference as NSString).length))
        XCTAssertEqual(shown.cid, cid)
        XCTAssertEqual(shown.width, .fit, "a new image starts at Best fit")
        XCTAssertEqual(shown.token.pixelWidth, 1480)
        XCTAssertNotNil(shown.token.thumbnail)
        XCTAssertEqual(shown.content.title, "![Fjord](Fjord.png){width=fit}")
        XCTAssertTrue(shown.content.detail.hasPrefix("PNG · "), shown.content.detail)
        XCTAssertTrue(shown.content.detail.hasSuffix(" · sent inline"), shown.content.detail)
        XCTAssertEqual(shown.content.size, "Best fit")
        XCTAssertTrue(chip.superview === textView)
        XCTAssertEqual(chip.frame.size, CGSize(width: shown.chipWidth, height: InlineImageTokenChip.height))
        XCTAssertGreaterThan(shown.chipWidth, 200)
        XCTAssertLessThanOrEqual(chip.frame.maxX, textView.bounds.maxX)

        // The reference takes the chip's width and nothing more, on a line made for the chip.
        let layout: NSLayoutManager = try XCTUnwrap(textView.layoutManager)
        let first: Int = layout.glyphIndexForCharacter(at: shown.range.location)
        let last: Int = layout.glyphIndexForCharacter(at: shown.end)
        let line: NSRect = layout.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
        XCTAssertEqual(line.height, InlineImageTokenChip.height + 2 * ImageTokenLayout.lineMargin)
        XCTAssertEqual(layout.location(forGlyphAt: first).x, layout.location(forGlyphAt: last).x, "the hidden characters take no room")
        let origin: NSPoint = textView.textContainerOrigin
        XCTAssertEqual(chip.frame.minX, (origin.x + line.minX + layout.location(forGlyphAt: last).x).rounded())
        XCTAssertGreaterThan(chip.frame.minX, 20, "after Hello")
        XCTAssertEqual(chip.frame.midY, origin.y + line.midY, accuracy: 1)
        XCTAssertNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: shown.range.location, effectiveRange: nil))

        // Text typed after the chip is ordinary text on the same line.
        textView.insertText(" bye", replacementRange: textView.selectedRange())
        Self.spin()
        XCTAssertEqual(textView.imageTokenViews.count, 1)
        let after: Int = layout.glyphIndexForCharacter(at: (textView.string as NSString).length - 1)
        XCTAssertGreaterThan(layout.location(forGlyphAt: after).x, layout.location(forGlyphAt: last).x + shown.chipWidth)
    }

    /// The chip is one piece: the cursor does not stop inside it, a
    /// selection that ends inside it takes all of it, and Delete next to
    /// it removes the whole reference.
    func testTheChipIsOnePiece() throws {
        let chip: NSRange = NSRange(location: 6, length: 20)
        let none: NSRange = NSRange(location: 0, length: 0)
        XCTAssertEqual(ImageTokenLayout.selection(NSRange(location: 7, length: 0), from: NSRange(location: 6, length: 0), chips: [chip]).location, 26)
        XCTAssertEqual(ImageTokenLayout.selection(NSRange(location: 25, length: 0), from: NSRange(location: 26, length: 0), chips: [chip]).location, 6)
        XCTAssertEqual(ImageTokenLayout.selection(NSRange(location: 6, length: 0), from: none, chips: [chip]), NSRange(location: 6, length: 0))
        XCTAssertEqual(ImageTokenLayout.selection(NSRange(location: 26, length: 0), from: none, chips: [chip]), NSRange(location: 26, length: 0))
        XCTAssertEqual(ImageTokenLayout.selection(NSRange(location: 2, length: 8), from: none, chips: [chip]), NSRange(location: 2, length: 24))
        XCTAssertEqual(ImageTokenLayout.selection(NSRange(location: 10, length: 20), from: none, chips: [chip]), NSRange(location: 6, length: 24))
        XCTAssertEqual(ImageTokenLayout.selection(NSRange(location: 2, length: 4), from: none, chips: [chip]), NSRange(location: 2, length: 4))

        let model: ComposeModel = try composeModel()
        let textView: MarkdownEditor.MarkdownTextView = try editor(model)
        textView.insertText("Hello ", replacementRange: textView.selectedRange())
        model.insertInlineImage(try image())
        Self.spin()
        textView.insertText(" bye", replacementRange: textView.selectedRange())
        // The typing is an undo step of its own.
        textView.breakUndoCoalescing()
        Self.spin()
        let whole: String = textView.string
        let length: Int = (whole as NSString).length
        textView.setSelectedRange(NSRange(location: 9, length: 0))
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 6, length: 0), "not inside the chip")

        textView.setSelectedRange(NSRange(location: length - 4, length: 0))
        textView.deleteBackward(nil)
        Self.spin()
        XCTAssertEqual(textView.string, "Hello  bye")
        XCTAssertEqual(model.draft.markdown, "Hello  bye")
        XCTAssertEqual(textView.imageTokenViews.count, 0)

        textView.undoManager?.undo()
        Self.spin()
        XCTAssertEqual(textView.string, whole)
        XCTAssertEqual(textView.imageTokenViews.count, 1)
        textView.setSelectedRange(NSRange(location: 6, length: 0))
        textView.deleteForward(nil)
        Self.spin()
        XCTAssertEqual(textView.string, "Hello  bye")
    }

    /// The chip's menu asks the editor for a width: the editor writes it
    /// after the reference as one edit, the chip follows,
    /// and Undo takes only the width back.
    func testARequestedWidthIsWrittenAsOneUndoableEdit() throws {
        let model: ComposeModel = try composeModel()
        let textView: MarkdownEditor.MarkdownTextView = try editor(model)
        model.insertInlineImage(try image())
        Self.spin()
        let cid: String = try XCTUnwrap(model.draft.attachments.first?.inlineCid)
        let reference: String = InlineImages.reference(name: "Fjord", cid: cid)

        model.requestInlineImageWidth(240, cid: cid)
        Self.spin()
        XCTAssertEqual(textView.string, reference + "{width=240}")
        XCTAssertEqual(model.draft.markdown, reference + "{width=240}")
        XCTAssertEqual(model.inlineImageWidth(cid: cid), 240)
        XCTAssertEqual(textView.imageTokenViews.first?.reference?.width, 240)

        // The same request again (a re-render) writes nothing; a new one replaces the width.
        Self.spin()
        XCTAssertEqual(textView.string, reference + "{width=240}")
        model.requestInlineImageWidth(640, cid: cid)
        Self.spin()
        XCTAssertEqual(textView.string, reference + "{width=640}")

        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, reference + "{width=240}")
        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, reference + "{width=fit}", "as it was inserted")
        XCTAssertEqual(model.draft.attachments.count, 1, "the image stays")
        XCTAssertEqual(textView.imageTokenViews.first?.reference?.width, .fit)

        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(model.draft.attachments.count, 0)
        XCTAssertEqual(textView.imageTokenViews.count, 0)
    }

    /// The pop-up in the text writes the width itself, on every reference
    /// to the image, and Original removes it.
    func testThePopUpInTheTextSetsTheWidth() throws {
        let model: ComposeModel = try composeModel()
        let textView: MarkdownEditor.MarkdownTextView = try editor(model)
        model.insertInlineImage(try image())
        Self.spin()
        let cid: String = try XCTUnwrap(model.draft.attachments.first?.inlineCid)
        let reference: String = InlineImages.reference(name: "Fjord", cid: cid)
        textView.insertText(" and " + reference, replacementRange: textView.selectedRange())
        Self.spin()
        XCTAssertEqual(textView.imageTokenViews.count, 2)

        textView.setImageWidth(400, cid: cid)
        XCTAssertEqual(textView.string, reference + "{width=400} and " + reference + "{width=400}")
        XCTAssertEqual(model.draft.markdown, textView.string)
        XCTAssertEqual(textView.imageTokenViews.map { $0.reference?.width }, [400, 400])

        textView.setImageWidth(.fit, cid: cid)
        XCTAssertEqual(textView.string, reference + "{width=fit} and " + reference + "{width=fit}")
        XCTAssertEqual(textView.imageTokenViews.map { $0.reference?.width }, [.fit, .fit])

        textView.setImageWidth(nil, cid: cid)
        XCTAssertEqual(textView.string, reference + " and " + reference)
        textView.setImageWidth(nil, cid: cid)
        XCTAssertEqual(textView.string, reference + " and " + reference, "nothing to change")
    }

    /// An editor that does not know the draft's images, and a reference to
    /// an image the draft does not have, get no chip.
    func testNoPopUpWithoutAKnownImage() throws {
        let model: ComposeModel = try composeModel()
        let plain: MarkdownEditor.MarkdownTextView = try editor(model, knowsImages: false)
        model.insertInlineImage(try image())
        Self.spin()
        XCTAssertEqual(plain.imageTokenViews.count, 0)

        let other: ComposeModel = try composeModel()
        let textView: MarkdownEditor.MarkdownTextView = try editor(other)
        textView.insertText("![Typed](cid:nothing@rimu)", replacementRange: textView.selectedRange())
        Self.spin()
        XCTAssertEqual(textView.imageTokenViews.count, 0)
    }

    /// The menus with "Reduce file size" on the panel: the line toggles,
    /// a line that cannot be chosen is passed over by the keys and by a
    /// click, and the file size menu opens above its button.
    func testReductionMenusOnThePanel() throws {
        let window: NSWindow = buttonWindow()
        let content: NSView = try XCTUnwrap(window.contentView)
        // In the middle both sides have room.
        let button: NSView = NSView(frame: NSRect(x: 20, y: 130, width: 80, height: 30))
        content.addSubview(button)
        let panel: TextMenuPanel = TextMenuPanel.shared
        let buttonFrame: CGRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        var toggles: Int = 0
        var widths: [InlineImageWidth?] = []
        let offered: ImageReductionChoice = ImageReductionChoice(
            isChosen: false, originalBytes: 4000, measure: .reduced(bytes: 1000, format: .png))

        ImageSizeMenu.toggle(
            opener: "size", anchor: button, current: nil, original: 1480, reduction: offered, onChoose: { widths.append($0) },
            onToggleReduction: { toggles += 1 })
        XCTAssertEqual(panel.highlighted, "original", "the current size, not the reduce line")
        XCTAssertTrue(panel.handle(.down))
        XCTAssertEqual(panel.highlighted, ImageSizeMenu.reduceID, "past the hairline")
        XCTAssertTrue(panel.handle(.run))
        XCTAssertEqual(toggles, 1)
        XCTAssertEqual(widths.count, 0, "no size was chosen")
        XCTAssertNil(panel.opener)

        let useless: ImageReductionChoice = ImageReductionChoice(isChosen: true, originalBytes: 4000, measure: .noSaving)
        ImageSizeMenu.toggle(
            opener: "size", anchor: button, current: nil, original: 1480, reduction: useless, onChoose: { widths.append($0) },
            onToggleReduction: { toggles += 1 })
        XCTAssertTrue(panel.handle(.down))
        XCTAssertEqual(panel.highlighted, "original", "the line that cannot be chosen is passed over")
        panel.choose(ImageSizeMenu.reduceID)
        XCTAssertEqual(toggles, 1, "and a click on it does nothing")
        XCTAssertEqual(panel.opener, "size", "the menu stays open")
        panel.close()

        var chosen: [Bool] = []
        ImageFileSizeMenu.toggle(opener: "file", anchor: button, reduction: offered) { chosen.append($0) }
        XCTAssertEqual(panel.highlighted, ImageFileSizeMenu.originalID)
        let card: CGRect = try XCTUnwrap(panel.cardFrame)
        XCTAssertEqual(card.size, CGSize(width: 224, height: TextMenuCard.height(of: ImageFileSizeMenu.rows(offered))))
        XCTAssertEqual(card.minY, buttonFrame.maxY + 4, "above the button, though it fits under it")
        XCTAssertEqual(card.minX, buttonFrame.minX)
        XCTAssertTrue(panel.handle(.down))
        XCTAssertTrue(panel.handle(.run))
        XCTAssertEqual(chosen, [true])
        let on: ImageReductionChoice = ImageReductionChoice(
            isChosen: true, originalBytes: 4000, measure: .reduced(bytes: 1000, format: .png))
        ImageFileSizeMenu.toggle(opener: "file", anchor: button, reduction: on) { chosen.append($0) }
        XCTAssertEqual(panel.highlighted, ImageFileSizeMenu.reducedID)
        XCTAssertTrue(panel.handle(.up))
        XCTAssertTrue(panel.handle(.run))
        XCTAssertEqual(chosen, [true, false])
    }

    /// The menu's lines: the four sizes with their widths, a check on the current one.
    func testMenuRows() {
        let rows: [TextMenuRow] = ImageSizeMenu.rows(current: nil, original: 1480, reduction: nil)
        XCTAssertEqual(rows.map(\.title), ["Small", "Medium", "Large", "Best fit", "Original"])
        XCTAssertEqual(rows.map(\.trailing), ["240 px", "400 px", "640 px", nil, "1480 px"])
        XCTAssertEqual(rows.map(\.checked), [false, false, false, false, true])
        XCTAssertEqual(ImageSizeMenu.rows(current: 400, original: 1480, reduction: nil).map(\.checked), [false, true, false, false, false])
        XCTAssertEqual(ImageSizeMenu.rows(current: .fit, original: 1480, reduction: nil).map(\.checked), [false, false, false, true, false])
        XCTAssertEqual(
            ImageSizeMenu.rows(current: 300, original: 1480, reduction: nil).map(\.checked), [false, false, false, false, false],
            "a width typed by hand checks nothing")
    }

    /// The menu opens at its button inside the window (above a button at
    /// the window's lower edge), follows the arrows, reports the choice
    /// after closing, and a second toggle or Esc closes it.
    func testMenuPanel() throws {
        let window: NSWindow = buttonWindow()
        let content: NSView = try XCTUnwrap(window.contentView)
        let low: NSView = NSView(frame: NSRect(x: 20, y: 250, width: 80, height: 30))
        let high: NSView = NSView(frame: NSRect(x: 20, y: 10, width: 80, height: 30))
        content.addSubview(low)
        content.addSubview(high)
        var chosen: [InlineImageWidth?] = []
        let panel: TextMenuPanel = TextMenuPanel.shared

        ImageSizeMenu.toggle(
            opener: "low", anchor: low, current: nil, original: 1480, reduction: nil, onChoose: { chosen.append($0) },
            onToggleReduction: {})
        XCTAssertEqual(panel.opener, "low")
        XCTAssertEqual(panel.highlighted, "original")
        let lowFrame: CGRect = window.convertToScreen(low.convert(low.bounds, to: nil))
        let card: CGRect = try XCTUnwrap(panel.cardFrame)
        XCTAssertEqual(card.size, CGSize(width: 224, height: TextMenuCard.height(of: ImageSizeMenu.rows(current: nil, original: 1480, reduction: nil))))
        XCTAssertEqual(card.minX, lowFrame.minX)
        XCTAssertEqual(card.minY, lowFrame.maxY + 4, "above: it does not fit under the button inside the window")
        XCTAssertTrue(panel.panel?.parent === window)

        XCTAssertTrue(panel.handle(.up))
        XCTAssertEqual(panel.highlighted, "fit")
        XCTAssertTrue(panel.handle(.up))
        XCTAssertTrue(panel.handle(.up))
        XCTAssertTrue(panel.handle(.up))
        XCTAssertTrue(panel.handle(.up))
        XCTAssertEqual(panel.highlighted, "small", "stops at the first line")
        XCTAssertTrue(panel.handle(.down))
        XCTAssertTrue(panel.handle(.run))
        XCTAssertEqual(chosen, [400])
        XCTAssertNil(panel.opener)
        XCTAssertNil(panel.panel?.parent)
        XCTAssertFalse(panel.handle(.down), "a closed menu takes no keys")

        ImageSizeMenu.toggle(
            opener: "high", anchor: high, current: 240, original: 1480, reduction: nil, onChoose: { chosen.append($0) },
            onToggleReduction: {})
        XCTAssertEqual(panel.highlighted, "small")
        let highFrame: CGRect = window.convertToScreen(high.convert(high.bounds, to: nil))
        XCTAssertEqual(try XCTUnwrap(panel.cardFrame).maxY, highFrame.minY - 4, "below the button")
        ImageSizeMenu.toggle(
            opener: "low", anchor: low, current: nil, original: 1480, reduction: nil, onChoose: { chosen.append($0) },
            onToggleReduction: {})
        XCTAssertEqual(panel.opener, "low", "another button's menu replaces the open one")
        ImageSizeMenu.toggle(
            opener: "low", anchor: low, current: nil, original: 1480, reduction: nil, onChoose: { chosen.append($0) },
            onToggleReduction: {})
        XCTAssertNil(panel.opener, "the same button closes it")

        ImageSizeMenu.toggle(
            opener: "high", anchor: high, current: 240, original: 1480, reduction: nil, onChoose: { chosen.append($0) },
            onToggleReduction: {})
        panel.choose("original")
        XCTAssertEqual(chosen, [400, nil])
        ImageSizeMenu.toggle(
            opener: "high", anchor: high, current: 240, original: 1480, reduction: nil, onChoose: { chosen.append($0) },
            onToggleReduction: {})
        XCTAssertTrue(panel.handle(.close))
        XCTAssertNil(panel.opener)
        XCTAssertEqual(chosen, [400, nil])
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
