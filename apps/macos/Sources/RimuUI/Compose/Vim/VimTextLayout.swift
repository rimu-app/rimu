import AppKit

/// Where the characters of a text view are on screen: for `j` and `k`, which
/// move by wrapped lines, for half pages and for the block cursor.
@MainActor
struct VimTextLayout: VimView {
    /// A line on screen.
    private struct Line {
        /// Its characters, a line break at its end included.
        let range: NSRange
        /// Its box, in the text container.
        let frame: NSRect
    }

    /// The text view.
    let textView: NSTextView
    /// Its text.
    let text: VimText

    /// How many lines half of what is visible has.
    var halfPageLines: Int {
        let height: CGFloat = textView.enclosingScrollView?.contentView.bounds.height ?? textView.visibleRect.height
        let paragraph: NSParagraphStyle? = textView.defaultParagraphStyle
        let lineHeight: CGFloat = max(paragraph?.minimumLineHeight ?? 0, 1)
        return max(Int(height / lineHeight / 2), 1)
    }

    /// Move by lines on screen.
    ///
    /// - Parameters:
    ///   - index: Where the cursor is.
    ///   - lines: How many lines down, or up when negative.
    ///   - column: The horizontal position to keep, if any.
    /// - Returns: Where it ends.
    func move(from index: Int, lines: Int, column: CGFloat?) -> VimVerticalMove? {
        guard var line = line(at: index) else {
            return nil
        }
        let kept: CGFloat = column ?? leftEdge(of: index, in: line)
        let start: Int = line.range.location
        for _ in 0..<abs(lines) {
            let next: Line? = lines > 0
                ? self.line(at: NSMaxRange(line.range), after: line)
                : line.range.location > 0 ? self.line(at: line.range.location - 1) : nil
            guard let next else {
                break
            }
            line = next
        }
        guard line.range.location != start else {
            return nil
        }
        return VimVerticalMove(index: self.index(at: kept, in: line), column: kept)
    }

    /// What the block cursor stands on.
    ///
    /// - Parameters:
    ///   - index: The cursor.
    ///   - height: The block's height; it is centred on the font's own.
    /// - Returns: The place.
    func cursor(at index: Int, height: CGFloat) -> VimCursorView.Place {
        let origin: NSPoint = textView.textContainerOrigin
        guard let line = line(at: index) else {
            return VimCursorView.Place(
                frame: NSRect(origin: origin, size: NSSize(width: spaceWidth, height: height)), character: nil, baseline: 0,
                isOutlined: false)
        }
        let left: CGFloat = leftEdge(of: index, in: line)
        let baseline: CGFloat = origin.y + self.baseline(of: index, in: line)
        let font: NSFont = self.font(at: index)
        let top: CGFloat = (baseline - (font.ascender + font.descender + height) / 2).rounded()
        guard !text.isLineEnd(index) else {
            return VimCursorView.Place(
                frame: NSRect(x: origin.x + left, y: top, width: spaceWidth, height: height), character: nil, baseline: 0,
                isOutlined: false)
        }
        let end: Int = text.next(index)
        let isImage: Bool = text.atoms.contains { $0.location == index }
        let width: CGFloat = max(rightEdge(of: index, in: line) - left, 1)
        let block: NSRect = isImage
            ? NSRect(x: origin.x + left, y: origin.y + line.frame.minY, width: width, height: line.frame.height)
            : NSRect(x: origin.x + left, y: top, width: width, height: height)
        let isTab: Bool = text.sign(at: index) == 0x09
        return VimCursorView.Place(
            frame: isTab ? NSRect(x: block.minX, y: block.minY, width: min(width, spaceWidth), height: height) : block,
            character: isImage || isTab ? nil : textView.textStorage?.attributedSubstring(from: NSRange(location: index, length: end - index)),
            baseline: baseline, isOutlined: isImage)
    }

    /// The width of a space in the body font.
    private var spaceWidth: CGFloat {
        (" " as NSString).size(withAttributes: [.font: bodyFont]).width
    }

    /// The font of plain text.
    private var bodyFont: NSFont {
        textView.typingAttributes[.font] as? NSFont ?? textView.font ?? .systemFont(ofSize: NSFont.systemFontSize)
    }

    /// The font of a character.
    ///
    /// - Parameter index: The character, or the end of the text.
    /// - Returns: The font.
    private func font(at index: Int) -> NSFont {
        guard index < text.length else {
            return bodyFont
        }
        return textView.textStorage?.attribute(.font, at: index, effectiveRange: nil) as? NSFont ?? bodyFont
    }

    /// The baseline of a character, in the text container.
    ///
    /// - Parameters:
    ///   - index: The character, or the end of the text.
    ///   - line: Its line.
    /// - Returns: The vertical position.
    private func baseline(of index: Int, in line: Line) -> CGFloat {
        // The end of a line has no letter to go by, so the one before it says.
        let letter: Int = text.isLineEnd(index) ? text.previous(index) : index
        guard letter >= line.range.location, letter < index || !text.isLineEnd(index), let layout = textView.layoutManager else {
            // An empty line: one higher than its font has the room above the letters.
            return line.frame.maxY + bodyFont.descender
        }
        return line.frame.minY + layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: letter)).y
    }

    // MARK: Lines

    /// The line on screen that holds a character.
    ///
    /// - Parameters:
    ///   - index: The character; the end of the text belongs to the last line.
    ///   - line: The line before, when the one after it is asked for.
    /// - Returns: The line, or `nil` when there is none after `line`, or no layout.
    private func line(at index: Int, after line: Line? = nil) -> Line? {
        guard let layout = textView.layoutManager, let container = textView.textContainer else {
            return nil
        }
        layout.ensureLayout(for: container)
        if index >= text.length {
            if text.isLineStart(text.length) {
                // The empty last line has no characters.
                let extra: Line = Line(range: NSRange(location: text.length, length: 0), frame: layout.extraLineFragmentRect)
                return line?.range == extra.range ? nil : extra
            }
            guard line == nil else {
                return nil
            }
        }
        var glyphs: NSRange = NSRange()
        let glyph: Int = layout.glyphIndexForCharacter(at: min(index, max(text.length - 1, 0)))
        guard glyph < layout.numberOfGlyphs else {
            return nil
        }
        let frame: NSRect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
        return Line(range: layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), frame: frame)
    }

    /// The character of a line at a horizontal position.
    ///
    /// - Parameters:
    ///   - position: The position; infinite for the end of the line.
    ///   - line: The line.
    /// - Returns: Its offset; the end of the line of the text when the position is behind the last character.
    private func index(at position: CGFloat, in line: Line) -> Int {
        let end: Int = NSMaxRange(line.range)
        var index: Int = line.range.location
        while index < end, !text.isLineEnd(index) {
            let next: Int = text.next(index)
            if position.isFinite && rightEdge(of: index, in: line) > position + 0.5 {
                return index
            }
            if next >= end, !text.isLineEnd(next) {
                // The line wraps here.
                return index
            }
            index = next
        }
        return index
    }

    /// Where a character starts in its line.
    ///
    /// - Parameters:
    ///   - index: The character, or the end of the line.
    ///   - line: The line.
    /// - Returns: The horizontal position in the text container.
    private func leftEdge(of index: Int, in line: Line) -> CGFloat {
        guard !text.isLineEnd(index) else {
            return index > line.range.location ? rightEdge(of: text.previous(index), in: line) : line.frame.minX + padding
        }
        return box(of: index).minX
    }

    /// Where a character ends in its line.
    ///
    /// - Parameters:
    ///   - index: The character.
    ///   - line: The line.
    /// - Returns: The horizontal position in the text container.
    private func rightEdge(of index: Int, in line: Line) -> CGFloat {
        max(box(of: index).maxX, line.frame.minX + padding)
    }

    /// The box of a character in the text container.
    ///
    /// - Parameter index: The character; an image chip's is that of its
    ///   last character, the only one with room.
    /// - Returns: The box.
    private func box(of index: Int) -> NSRect {
        guard let layout = textView.layoutManager, let container = textView.textContainer else {
            return .zero
        }
        let end: Int = text.next(index)
        let isImage: Bool = text.atoms.contains { $0.location == index }
        let characters: NSRange = isImage ? NSRange(location: end - 1, length: 1) : NSRange(location: index, length: end - index)
        return layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil), in: container)
    }

    /// The space the text container keeps at the start of each line.
    private var padding: CGFloat {
        textView.textContainer?.lineFragmentPadding ?? 0
    }
}
