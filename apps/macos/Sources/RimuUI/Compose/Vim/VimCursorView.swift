import AppKit

/// The block cursor of Normal and Visual (Figma "Vim mode"): accent/default
/// with the character in text/on-accent, radius 1; without the keyboard a
/// 1 pt outline. It lies over the text and takes no clicks.
final class VimCursorView: NSView {
    /// What the cursor stands on.
    struct Place: Equatable {
        /// The block, in the text view.
        let frame: NSRect
        /// The character, in the text's font; `nil` where there is none.
        let character: NSAttributedString?
        /// The character's baseline, in the text view.
        let baseline: CGFloat
        /// Whether something is drawn there that a filled block would hide (an image chip).
        let isOutlined: Bool
    }

    /// What the cursor stands on.
    private(set) var place: Place?
    /// Whether the block is filled.
    private(set) var isFilled: Bool = false

    /// The same coordinates as the text view.
    override var isFlipped: Bool { true }

    /// Clicks go to the text under it.
    ///
    /// - Parameter point: The point.
    /// - Returns: No view.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Show the cursor.
    ///
    /// - Parameters:
    ///   - place: What it stands on.
    ///   - isFilled: Whether the text has the keyboard.
    func show(_ place: Place, isFilled: Bool) {
        self.place = place
        self.isFilled = isFilled && !place.isOutlined
        frame = place.frame
        isHidden = false
        needsDisplay = true
    }

    /// Draw the block with its character, or the outline.
    ///
    /// - Parameter dirtyRect: Unused; the block is small.
    override func draw(_ dirtyRect: NSRect) {
        guard let place else {
            return
        }
        let accent: NSColor = NSColor(Palette.accent)
        guard isFilled else {
            accent.setStroke()
            let outline: NSBezierPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 1, yRadius: 1)
            outline.lineWidth = 1
            outline.stroke()
            return
        }
        accent.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1, yRadius: 1).fill()
        if let character = place.character {
            let text: NSMutableAttributedString = NSMutableAttributedString(attributedString: character)
            text.addAttribute(
                .foregroundColor, value: NSColor(Palette.textOnAccent), range: NSRange(location: 0, length: text.length))
            // Without a line fragment origin the text is drawn on its baseline.
            text.draw(with: NSRect(x: 0, y: place.baseline - place.frame.minY, width: .infinity, height: 0), options: [])
        }
    }
}
