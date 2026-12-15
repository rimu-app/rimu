import AppKit
import SwiftUI

/// What a source text view shows: one of the two views of a message's source.
struct SourceDocument: Equatable {
    /// The view showing.
    let view: MessageSourceView
    /// The message's headers, in order.
    let headers: [SourceHeader]
    /// The raw message as shown.
    let raw: RawMessageText
}

/// What the text was drawn with; a change builds the text again.
struct SourceLook: Equatable {
    /// The active theme.
    let theme: Theme
    /// The text size's factor.
    let scale: CGFloat
    /// Whether Increase Contrast is on.
    let increasedContrast: Bool
}

/// The text of the message source window as attributed text. Pure but for
/// reading the active theme's colours and the text size.
@MainActor
enum SourceTextBuilder {
    /// The width of the header name column (Figma 180).
    static let nameWidth: CGFloat = 180
    /// The gap between a header's name and its value (Figma 16).
    static let nameGap: CGFloat = 16
    /// The space above and below a header's text inside its row (Figma 8).
    static let rowPadding: CGFloat = 8

    /// The attributed text of a document.
    ///
    /// - Parameter document: The view and the message's content.
    /// - Returns: The Headers rows or the raw text.
    static func text(for document: SourceDocument) -> NSAttributedString {
        switch document.view {
        case .headers:
            return headers(document.headers)
        case .raw:
            return raw(document.raw)
        }
    }

    /// The Raw Message view (Figma "Source" 545:67756): the message in
    /// the Mono style on a 20 pt line, text/primary, with header names and
    /// MIME boundary lines in text/secondary.
    ///
    /// - Parameter raw: The raw message as shown.
    /// - Returns: The text.
    static func raw(_ raw: RawMessageText) -> NSAttributedString {
        let paragraph: NSMutableParagraphStyle = NSMutableParagraphStyle()
        let lineHeight: CGFloat = Metrics.scaled(20)
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        let text: NSMutableAttributedString = NSMutableAttributedString(
            string: raw.text,
            attributes: [
                .font: Typography.markdownEditorFont(), .foregroundColor: Palette.nsColor(.textPrimary),
                .paragraphStyle: paragraph,
            ])
        let dimmed: NSColor = Palette.nsColor(.textSecondary)
        for range in raw.dimmedRanges() {
            text.addAttribute(.foregroundColor, value: dimmed, range: range)
        }
        return text
    }

    /// The Headers view (Figma "Headers" 547:68341): one paragraph per
    /// header, the name (Body Medium, text/secondary) in a 180 pt column,
    /// the value (Mono on a 20 pt line, text/primary) after a 16 pt gap,
    /// wrapping under itself. The 1 pt line under each row is drawn by the
    /// text view (`SourceNSTextView`) in the space the paragraph leaves.
    ///
    /// - Parameter headers: The headers, in order.
    /// - Returns: The text.
    static func headers(_ headers: [SourceHeader]) -> NSAttributedString {
        let column: CGFloat = Metrics.scaled(nameWidth + nameGap)
        let paragraph: NSMutableParagraphStyle = NSMutableParagraphStyle()
        let lineHeight: CGFloat = Metrics.scaled(20)
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: column)]
        paragraph.defaultTabInterval = column
        paragraph.headIndent = column
        // 8 under the text, the 1 pt line, 8 above the next row's text.
        paragraph.paragraphSpacing = 2 * rowPadding + 1
        paragraph.lineBreakMode = .byWordWrapping
        let nameAttributes: [NSAttributedString.Key: Any] = [
            .font: Typography.nsSystemFont(13, weight: .medium), .foregroundColor: Palette.nsColor(.textSecondary),
            .paragraphStyle: paragraph,
        ]
        let valueAttributes: [NSAttributedString.Key: Any] = [
            .font: Typography.markdownEditorFont(), .foregroundColor: Palette.nsColor(.textPrimary),
            .paragraphStyle: paragraph,
        ]
        let text: NSMutableAttributedString = NSMutableAttributedString()
        for header in headers {
            text.append(NSAttributedString(string: header.name, attributes: nameAttributes))
            // A tab inside a value would jump a column; a line break would start a row.
            let value: String = header.value
                .replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            text.append(NSAttributedString(string: "\t" + value + "\n", attributes: valueAttributes))
        }
        return text
    }
}

/// The text of a message's source in a scrolling AppKit text view: it can
/// be selected and copied but not edited, wraps to the window, and `⌘F`
/// opens the system's find bar over it (`⌘G` and `⇧⌘G` step through the
/// matches).
struct SourceTextView: NSViewRepresentable {
    /// What to show.
    let document: SourceDocument
    /// What it is drawn with.
    let look: SourceLook

    /// Create the scroll view with its text view.
    ///
    /// - Parameter context: The coordinator.
    /// - Returns: The scroll view.
    func makeNSView(context: Context) -> NSScrollView {
        // An explicit TextKit 1 stack: the row lines are drawn from its line fragments.
        let storage: NSTextStorage = NSTextStorage()
        let layout: NSLayoutManager = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container: NSTextContainer = NSTextContainer(
            size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let textView: SourceNSTextView = SourceNSTextView(frame: .zero, textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticLinkDetectionEnabled = false
        let scroll: NSScrollView = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        apply(to: textView, coordinator: context.coordinator)
        // The window's keys go to the text at once: select all, copy, find.
        DispatchQueue.main.async { [weak textView] in
            guard let textView, let window = textView.window else {
                return
            }
            window.makeFirstResponder(textView)
        }
        return scroll
    }

    /// Show another document, or the same one with other colours or sizes.
    ///
    /// - Parameters:
    ///   - scroll: The scroll view.
    ///   - context: The coordinator.
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? SourceNSTextView else {
            return
        }
        guard context.coordinator.document != document || context.coordinator.look != look else {
            return
        }
        apply(to: textView, coordinator: context.coordinator)
    }

    /// Create the coordinator.
    ///
    /// - Returns: A coordinator that has shown nothing yet.
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// Put the document's text into the text view, from the top.
    ///
    /// - Parameters:
    ///   - textView: The text view.
    ///   - coordinator: Remembers what is shown.
    private func apply(to textView: SourceNSTextView, coordinator: Coordinator) {
        let viewChanged: Bool = coordinator.document?.view != document.view
        coordinator.document = document
        coordinator.look = look
        textView.drawsRowLines = document.view == .headers
        textView.rowLineColor = Palette.nsColor(.borderSubtle)
        // Figma: 8 above the first header row, 16 above the raw text; 20 at the sides, 16 below.
        let top: CGFloat = document.view == .headers ? SourceTextBuilder.rowPadding : 16
        textView.textContainerInset = NSSize(width: 20, height: top)
        textView.selectedTextAttributes = [.backgroundColor: Palette.nsColor(.selected)]
        textView.textStorage?.setAttributedString(SourceTextBuilder.text(for: document))
        textView.setAccessibilityLabel(document.view.title)
        if viewChanged {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scroll(.zero)
        }
        textView.needsDisplay = true
    }

    /// Remembers what the text view shows.
    final class Coordinator {
        /// The document shown.
        var document: SourceDocument?
        /// What it was drawn with.
        var look: SourceLook?
    }
}

/// The text view of the message source window: draws the 1 pt line under
/// each header row and takes `⌘F`, `⌘G` and `⇧⌘G` for the find bar
/// wherever the window's keyboard focus is.
final class SourceNSTextView: NSTextView {
    /// Whether a line is drawn under each paragraph (the Headers view).
    var drawsRowLines: Bool = false
    /// The lines' colour (border/subtle).
    var rowLineColor: NSColor = .separatorColor

    /// Draw the line under each header row that the rectangle shows: 8
    /// under the row's text, across the text's width.
    ///
    /// - Parameter rect: The rectangle being drawn.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard drawsRowLines, let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else {
            return
        }
        let origin: NSPoint = textContainerOrigin
        let visible: NSRect = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs: NSRange = layoutManager.glyphRange(forBoundingRect: visible, in: textContainer)
        let text: NSString = storage.string as NSString
        let width: CGFloat = textContainer.size.width
        let spacing: CGFloat = 2 * SourceTextBuilder.rowPadding + 1
        rowLineColor.setFill()
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, _ in
            let characters: NSRange = layoutManager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            guard characters.length > 0, text.character(at: NSMaxRange(characters) - 1) == 10 else {
                return
            }
            // The paragraph's spacing is part of its last line fragment: the line sits 8 into it.
            let y: CGFloat = fragment.maxY - spacing + SourceTextBuilder.rowPadding + origin.y
            NSRect(x: origin.x, y: y, width: width, height: 1).fill()
        }
    }

    /// `⌘F` shows the find bar, `⌘G` and `⇧⌘G` go to the next and the previous match.
    ///
    /// - Parameter event: The key press.
    /// - Returns: `true` when it was one of those keys.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags: NSEvent.ModifierFlags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let action: NSTextFinder.Action?
        switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("f", [.command]):
            action = .showFindInterface
        case ("g", [.command]):
            action = .nextMatch
        case ("g", [.command, .shift]):
            action = .previousMatch
        default:
            // Any other key: an open-ended set, left to the text view and the menus.
            action = nil
        }
        guard let action, window != nil else {
            return super.performKeyEquivalent(with: event)
        }
        let item: NSMenuItem = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
        return true
    }
}
