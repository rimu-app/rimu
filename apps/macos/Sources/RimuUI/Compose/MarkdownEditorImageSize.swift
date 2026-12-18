import AppKit
import SwiftUI

// The image chips inside the message text (Figma "Inline image token"):
// every reference to one of the draft's inline images is shown as a chip
// with a picture of the image, the reference with the file's name, a line
// about the file and the image size pop-up button.
//
// The draft keeps the plain Markdown (`![name](cid:id){width=240}`); only
// the layout changes. `ImageTokenLayout` gives the reference's characters
// no glyphs, except the last, which becomes a blank as wide as the chip,
// on a line high enough for it; the chip is a subview placed over that
// blank. The cursor never stops inside a chip, and Delete next to one
// takes the whole reference.

/// A reference in the editor's text that is shown as a chip.
struct ImageTokenReference: Equatable {
    /// The reference's range, a written width included.
    let range: NSRange
    /// The image's content id.
    let cid: String
    /// The width written after the reference, or `nil` for none (Original).
    let width: InlineImageWidth?
    /// The image.
    let token: InlineImageToken
    /// The chip's texts.
    let content: ImageTokenContent
    /// The chip's width.
    let chipWidth: CGFloat

    /// The location of the reference's last character, the one the chip stands on.
    var end: Int {
        NSMaxRange(range) - 1
    }
}

/// A chip inside the message text.
final class ImageTokenView: NSHostingView<AnyView> {
    /// What the chip shows now, if it has been filled in.
    var reference: ImageTokenReference?
    /// Identifies the chip's pop-up among the menu's openers.
    var opener: String = ""

    /// The arrow, not the text's I-beam, over the chip.
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}

/// The layout side of the image chips: which characters have no glyphs,
/// which stand for a chip and how wide, and how high a chip's line is.
final class ImageTokenLayout: NSObject, NSLayoutManagerDelegate {
    /// The room above and below a chip in its line.
    static let lineMargin: CGFloat = 2

    /// The characters without glyphs (a chip's reference but its last character).
    private(set) var hidden: IndexSet = IndexSet()
    /// The characters that stand for a chip, with the chip's width.
    private(set) var chips: [Int: CGFloat] = [:]
    /// The height of a line with a chip.
    private(set) var lineHeight: CGFloat = 0
    /// Whether the text changed since the references were read; they are
    /// read again before the next glyphs are made.
    var needsReferences: Bool = false
    /// Reads the references anew from the text and hands them to `set`.
    var readReferences: (() -> Void)?

    /// Take the references the glyphs are made from.
    ///
    /// - Parameters:
    ///   - references: The chips' references.
    ///   - chipHeight: The height of a chip.
    func set(_ references: [ImageTokenReference], chipHeight: CGFloat) {
        var hidden: IndexSet = IndexSet()
        var chips: [Int: CGFloat] = [:]
        for reference in references {
            if reference.range.length > 1 {
                hidden.insert(integersIn: reference.range.location..<reference.end)
            }
            chips[reference.end] = reference.chipWidth
        }
        self.hidden = hidden
        self.chips = chips
        lineHeight = chipHeight + 2 * Self.lineMargin
        needsReferences = false
    }

    /// Read the references again if the text changed since.
    private func refreshIfNeeded() {
        if needsReferences {
            needsReferences = false
            readReferences?()
        }
    }

    /// Make the glyphs of a run of text: none for the hidden characters of
    /// a chip's reference, a control glyph for its last character.
    ///
    /// - Parameters:
    ///   - layoutManager: The layout manager.
    ///   - glyphs: The glyphs AppKit made.
    ///   - properties: Their properties.
    ///   - characterIndexes: The character of each glyph.
    ///   - font: The run's font.
    ///   - glyphRange: The glyphs' range.
    /// - Returns: The number of glyphs stored, or 0 to let AppKit store its own.
    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>, font: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        refreshIfNeeded()
        guard !chips.isEmpty else {
            return 0
        }
        var changed: [NSLayoutManager.GlyphProperty] = []
        var touched: Bool = false
        changed.reserveCapacity(glyphRange.length)
        for index in 0..<glyphRange.length {
            let character: Int = characterIndexes[index]
            if hidden.contains(character) {
                changed.append(.null)
                touched = true
            } else if chips[character] != nil {
                changed.append(.controlCharacter)
                touched = true
            } else {
                changed.append(properties[index])
            }
        }
        guard touched else {
            return 0
        }
        changed.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                layoutManager.setGlyphs(glyphs, properties: base, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
            }
        }
        return glyphRange.length
    }

    /// A chip's last character is a blank the layout asks the width of.
    ///
    /// - Parameters:
    ///   - layoutManager: The layout manager.
    ///   - action: What AppKit would do.
    ///   - charIndex: The character.
    /// - Returns: `.whitespace` for a chip's character, else AppKit's own.
    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
        forControlCharacterAt charIndex: Int
    ) -> NSLayoutManager.ControlCharacterAction {
        chips[charIndex] == nil ? action : .whitespace
    }

    /// The room of a chip's blank: as wide as the chip.
    ///
    /// - Parameters:
    ///   - layoutManager: The layout manager.
    ///   - glyphIndex: The blank's glyph.
    ///   - textContainer: The text container.
    ///   - proposedRect: The line so far.
    ///   - glyphPosition: Where the blank starts.
    ///   - charIndex: The character.
    /// - Returns: The blank's box.
    func layoutManager(
        _ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int, for textContainer: NSTextContainer,
        proposedLineFragment proposedRect: NSRect, glyphPosition: NSPoint, characterIndex charIndex: Int
    ) -> NSRect {
        NSRect(x: glyphPosition.x, y: proposedRect.minY, width: chips[charIndex] ?? 0, height: proposedRect.height)
    }

    /// Make a line with a chip high enough for it, its text centred as before.
    ///
    /// - Parameters:
    ///   - layoutManager: The layout manager.
    ///   - lineFragmentRect: The line's box.
    ///   - lineFragmentUsedRect: The part of it the text uses.
    ///   - baselineOffset: The baseline, from the top of the line.
    ///   - textContainer: The text container.
    ///   - glyphRange: The line's glyphs.
    /// - Returns: Whether the line was changed.
    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard !chips.isEmpty else {
            return false
        }
        let characters: NSRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let extra: CGFloat = lineHeight - lineFragmentRect.pointee.height
        guard extra > 0, chips.keys.contains(where: { NSLocationInRange($0, characters) }) else {
            return false
        }
        lineFragmentRect.pointee.size.height += extra
        lineFragmentUsedRect.pointee.size.height += extra
        baselineOffset.pointee += extra / 2
        return true
    }

    /// Keep a selection out of the inside of the chips: a cursor that would
    /// land inside one goes on to its far side, and a selection that ends
    /// inside one takes the whole chip.
    ///
    /// - Parameters:
    ///   - proposed: The selection AppKit proposes.
    ///   - old: The selection before.
    ///   - chips: The chips' ranges.
    /// - Returns: The selection to use.
    static func selection(_ proposed: NSRange, from old: NSRange, chips: [NSRange]) -> NSRange {
        var start: Int = proposed.location
        var end: Int = NSMaxRange(proposed)
        for chip in chips {
            let inside: Range<Int> = (chip.location + 1)..<max(NSMaxRange(chip), chip.location + 1)
            if proposed.length == 0 {
                if inside.contains(start) {
                    let forward: Bool = start > old.location
                    return NSRange(location: forward ? NSMaxRange(chip) : chip.location, length: 0)
                }
                continue
            }
            if inside.contains(start) {
                start = chip.location
            }
            if inside.contains(end) {
                end = NSMaxRange(chip)
            }
        }
        return NSRange(location: start, length: end - start)
    }
}

extension MarkdownEditor.MarkdownTextView {
    /// The references shown as chips: those to an inline image of the
    /// draft that can be read as an image. None in an editor without
    /// images (`inlineImage` not set).
    ///
    /// - Returns: The references, in text order.
    func imageTokenReferences() -> [ImageTokenReference] {
        guard let inlineImage else {
            return []
        }
        let text: String = string
        let available: CGFloat = max((textContainer?.size.width ?? bounds.width) - 2 * (textContainer?.lineFragmentPadding ?? 0), 0)
        return InlineImages.matches(in: text).compactMap { match in
            guard let token = inlineImage(match.cid) else {
                return nil
            }
            let content: ImageTokenContent = ImageTokenContent(
                title: token.title(reference: String(text[match.range]), cid: match.cid), detail: token.detail,
                size: InlineImageSize.label(width: match.width))
            // A chip wider than the text shortens its reference instead.
            let width: CGFloat = available > 0 ? min(imageTokenWidth(content, token: token), available) : imageTokenWidth(content, token: token)
            return ImageTokenReference(
                range: NSRange(match.range, in: text), cid: match.cid, width: match.width, token: token, content: content,
                chipWidth: width)
        }
    }

    /// How wide a chip is with all of its text, measured once per content.
    ///
    /// - Parameters:
    ///   - content: The chip's texts.
    ///   - token: The image.
    /// - Returns: The width.
    private func imageTokenWidth(_ content: ImageTokenContent, token: InlineImageToken) -> CGFloat {
        if let known = imageTokenWidths[content] {
            return known
        }
        let probe: NSHostingView<AnyView> = NSHostingView(
            rootView: AnyView(
                InlineImageTokenChip(
                    token: token, content: content, opener: "", current: nil, onChoose: { _ in }, onToggleReduction: {}
                )
                .fixedSize()))
        let width: CGFloat = probe.fittingSize.width.rounded(.up)
        imageTokenWidths[content] = width
        return width
    }

    /// Bring the chips in line with the text: one chip per reference to a
    /// known image, the reference hidden under it, and the chip placed on
    /// its line. Skipped while an input method has marked text (done when
    /// it commits).
    func updateImageTokens() {
        guard !hasMarkedText() else {
            return
        }
        let references: [ImageTokenReference] = imageTokenReferences()
        let before: [ImageTokenReference] = imageTokenViews.compactMap(\.reference)
        imageTokenLayout.readReferences = { [weak self] in
            // AppKit lays text out on the main thread.
            MainActor.assumeIsolated {
                guard let self else {
                    return
                }
                self.imageTokenLayout.set(self.imageTokenReferences(), chipHeight: InlineImageTokenChip.height)
            }
        }
        imageTokenLayout.set(references, chipHeight: InlineImageTokenChip.height)
        while imageTokenViews.count > references.count {
            imageTokenViews.removeLast().removeFromSuperview()
        }
        while imageTokenViews.count < references.count {
            let view: ImageTokenView = ImageTokenView(rootView: AnyView(EmptyView()))
            addSubview(view)
            imageTokenViews.append(view)
        }
        for (index, reference) in references.enumerated() {
            let view: ImageTokenView = imageTokenViews[index]
            let shown: ImageTokenReference? = view.reference
            view.reference = reference
            guard shown?.content != reference.content || shown?.token != reference.token || shown?.cid != reference.cid
                || shown?.width != reference.width
            else {
                continue
            }
            let cid: String = reference.cid
            view.opener = "text-\(ObjectIdentifier(self).hashValue)-\(index)"
            view.rootView = AnyView(
                InlineImageTokenChip(
                    token: reference.token, content: reference.content, opener: view.opener, current: reference.width,
                    onChoose: { [weak self] width in
                        self?.setImageWidth(width, cid: cid)
                    },
                    onToggleReduction: { [weak self] in
                        self?.onToggleImageReduction?(cid)
                    }
                )
                .tint(Palette.accent))
        }
        // Where a chip came, went or changed, glyphs made before no longer
        // fit (the edit itself only renews the glyphs it touched).
        let changed: Bool =
            before.count != references.count
            || zip(before, references).contains { $0.cid != $1.cid || $0.range.length != $1.range.length || $0.chipWidth != $1.chipWidth }
        if changed, let layoutManager, let storage = textStorage {
            let whole: NSRange = NSRange(location: 0, length: storage.length)
            layoutManager.invalidateGlyphs(forCharacterRange: whole, changeInLength: 0, actualCharacterRange: nil)
            layoutManager.invalidateLayout(forCharacterRange: whole, actualCharacterRange: nil)
            MarkdownEditor.styleTokens(in: self)
        }
        placeImageTokens()
    }

    /// Put each chip over the blank that stands for it, centred in its
    /// line. Lays out the text up to the chips.
    func placeImageTokens() {
        guard let layoutManager, let storage = textStorage else {
            return
        }
        let origin: NSPoint = textContainerOrigin
        for view in imageTokenViews {
            guard let reference = view.reference, reference.end >= 0, reference.end < storage.length else {
                continue
            }
            let glyph: Int = layoutManager.glyphIndexForCharacter(at: reference.end)
            let fragment: NSRect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let location: NSPoint = layoutManager.location(forGlyphAt: glyph)
            let height: CGFloat = InlineImageTokenChip.height
            view.frame = NSRect(
                x: (origin.x + fragment.minX + location.x).rounded(),
                y: (origin.y + fragment.minY + (fragment.height - height) / 2).rounded(),
                width: reference.chipWidth, height: height)
        }
    }

    /// Write a width after every reference to an inline image, in place of
    /// the one written before, as one undoable edit. Nothing happens while
    /// an input method has marked text, or when the text already says so.
    ///
    /// - Parameters:
    ///   - width: The width, or `nil` to remove a written width (Original).
    ///   - cid: The image's content id.
    func setImageWidth(_ width: InlineImageWidth?, cid: String) {
        guard !hasMarkedText() else {
            return
        }
        let edited: String = InlineImages.settingWidth(width, of: cid, in: string)
        guard let change = TextReplacement.between(string, edited),
            shouldChangeText(in: change.range, replacementString: change.replacement)
        else {
            return
        }
        breakUndoCoalescing()
        textStorage?.replaceCharacters(in: change.range, with: change.replacement)
        didChangeText()
        undoManager?.setActionName(ImageSizeMenu.name)
        breakUndoCoalescing()
    }
}
