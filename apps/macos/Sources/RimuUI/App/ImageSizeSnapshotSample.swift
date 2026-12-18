import AppKit

/// The sample for a snapshot run of the inline image size pop-ups and menu
/// (the Figma frames of section 44, "Inline image size").
@MainActor
enum ImageSizeSnapshotSample {
    /// What the run shows.
    enum State: String, CaseIterable {
        /// The image at its own size, no menu.
        case original = "1"
        /// The image set to Small ("Compose, image set to Small").
        case small
        /// The attachment chip's menu open ("Compose, image size menu").
        case menu
        /// The image set to Best fit.
        case fit
        /// The menu opened from the pop-up in the text, the image set to
        /// Small ("Compose, image size menu in the text").
        case textMenu = "text-menu"
    }

    /// The frame's message around the image.
    ///
    /// - Parameter reference: The image's reference, with its width if any.
    /// - Returns: The Markdown.
    static func markdown(reference: String) -> String {
        """
        Hi Anna,

        Thanks, the invoice looks right. Two small things:

        - Can you add the **PO number** (`PO-4471`) to the header?
        - The timesheet says *38.5 h*, the invoice says 38 h.

        \(reference)

        I'll pay as soon as the corrected copy arrives.

        Gleb
        """
    }

    /// Open a compose window with the frame's subject, recipient, text,
    /// attached file and inline image, the preview on, in a state. Nothing
    /// is sent; the draft saves itself like any other (use a copy of the
    /// data directory).
    ///
    /// - Parameters:
    ///   - state: What to show.
    ///   - model: The window model.
    static func openCompose(_ state: State, in model: AppModel) async {
        model.composeNew()
        guard let compose = model.compose.models.values.first, let chart = chart() else {
            return
        }
        compose.draft.to = "Anna Petrova <anna@example.org>"
        compose.setSubject("Re: Invoice #2026-114 for November")
        compose.attach([IncomingFile(filename: "timesheet-signed.pdf", mime: "application/pdf", data: Data("%PDF-1.4".utf8))])
        guard let reference = compose.addInlineImage(IncomingFile(filename: "Hours by week.png", mime: "image/png", data: chart)),
            let cid = compose.draft.attachments.last?.inlineCid
        else {
            return
        }
        let width: InlineImageWidth?
        switch state {
        case .original, .menu:
            width = nil
        case .fit:
            width = InlineImageSize.fit.width
        case .small, .textMenu:
            width = InlineImageSize.small.width
        }
        compose.setMarkdown(markdown(reference: InlineImages.settingWidth(width, of: cid, in: reference)))
        _ = compose.handle(.togglePreview)
        // The window, its editor and the chips are laid out first, and the
        // reduced copy is measured (the menu shows its size).
        try? await Task.sleep(for: .seconds(1))
        await compose.imageReductionsSettled()
        let root: NSView? = NSApp.windows.first { window in
            window.isVisible && first(MarkdownEditor.MarkdownTextView.self, in: window.contentView) != nil
        }?.contentView
        switch state {
        case .original, .small, .fit:
            break
        case .menu:
            if let anchor = first(MenuAnchorView.self, in: root, where: { $0.opener?.hasPrefix("chip-") == true }),
                let opener = anchor.opener, let original = compose.inlineImagePixelWidth(cid: cid)
            {
                ImageSizeMenu.toggle(
                    opener: opener, anchor: anchor, current: width, original: original,
                    reduction: compose.draft.attachments.last.flatMap(compose.imageReductionChoice(for:)),
                    onChoose: { chosen in
                        compose.requestInlineImageWidth(chosen, cid: cid)
                    },
                    onToggleReduction: {
                        compose.toggleReducesFileSize(cid: cid)
                    })
            }
        case .textMenu:
            if let textView = first(MarkdownEditor.MarkdownTextView.self, in: root),
                let chip = textView.imageTokenViews.first, let reference = chip.reference,
                let anchor = first(MenuAnchorView.self, in: chip)
            {
                ImageSizeMenu.toggle(
                    opener: chip.opener, anchor: anchor, current: reference.width, original: reference.token.pixelWidth,
                    reduction: reference.token.reduction,
                    onChoose: { [weak textView] chosen in
                        textView?.setImageWidth(chosen, cid: cid)
                    },
                    onToggleReduction: {
                        compose.toggleReducesFileSize(cid: cid)
                    })
            }
        }
    }

    /// The frame's bar chart as a PNG, 1480 pixels wide.
    ///
    /// - Returns: The file's bytes, or `nil` when it cannot be drawn.
    static func chart() -> Data? {
        let size: NSSize = NSSize(width: 1480, height: 690)
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)
        else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(srgbRed: 0.89, green: 0.92, blue: 0.95, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        let heights: [CGFloat] = [230, 320, 270, 430, 360]
        for (index, height) in heights.enumerated() {
            let color: NSColor =
                index == 3
                ? NSColor(srgbRed: 0.12, green: 0.48, blue: 0.64, alpha: 1)
                : NSColor(srgbRed: 0.72, green: 0.85, blue: 0.91, alpha: 1)
            color.setFill()
            NSRect(x: 170 + CGFloat(index) * 235, y: 120, width: 160, height: height).fill()
        }
        NSColor(srgbRed: 0.72, green: 0.76, blue: 0.8, alpha: 1).setFill()
        NSRect(x: 120, y: 116, width: 1240, height: 4).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// The first view of a type in a view tree that passes a test.
    ///
    /// - Parameters:
    ///   - type: The view type.
    ///   - view: The root.
    ///   - matches: The test; every view of the type passes unless given.
    /// - Returns: The view, or `nil` when there is none.
    static func first<T: NSView>(_ type: T.Type, in view: NSView?, where matches: (T) -> Bool = { _ in true }) -> T? {
        guard let view else {
            return nil
        }
        if let match = view as? T, matches(match) {
            return match
        }
        for subview in view.subviews {
            if let match = first(type, in: subview, where: matches) {
                return match
            }
        }
        return nil
    }
}
