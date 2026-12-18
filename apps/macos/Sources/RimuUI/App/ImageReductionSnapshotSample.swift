import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The sample for a snapshot run of "Reduce file size" (the Figma frames
/// of section 47, "Reduce image file size"). The pictures are drawn here;
/// nothing is read from the mail store.
@MainActor
enum ImageReductionSnapshotSample {
    /// What the run shows.
    enum State: String, CaseIterable {
        /// The image size menu open from the attachment chip, "Reduce file
        /// size" off ("Compose, image size menu with Reduce file size").
        case menu
        /// The same with the line ticked ("Compose, Reduce file size ticked").
        case ticked
        /// An attached photo with its file size menu open, at Original
        /// ("Compose, attached image, file size menu").
        case attached
        /// The attached photo set to Reduced, its menu open.
        case attachedReduced = "attached-reduced"
    }

    /// Open a compose window with the frames' subject, recipient, text,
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
        // 96 KB, as in the frames.
        let pdf: Data = Data("%PDF-1.4".utf8) + Data(count: 96_000 - 8)
        compose.attach([IncomingFile(filename: "timesheet-signed.pdf", mime: "application/pdf", data: pdf)])
        guard let reference = compose.addInlineImage(IncomingFile(filename: "hours-w47.png", mime: "image/png", data: chart)),
            let cid = compose.draft.attachments.last?.inlineCid
        else {
            return
        }
        compose.setMarkdown(ImageSizeSnapshotSample.markdown(reference: reference.replacingOccurrences(of: "![hours-w47]", with: "![Hours by week]")))
        switch state {
        case .menu:
            break
        case .ticked:
            compose.toggleReducesFileSize(cid: cid)
        case .attached, .attachedReduced:
            if let photo = photo() {
                compose.attach([IncomingFile(filename: "IMG_2041.jpg", mime: "image/jpeg", data: photo)])
            }
            if state == .attachedReduced, let attached = compose.draft.attachments.last {
                compose.setReducesFileSize(true, attachment: attached.id)
            }
        }
        _ = compose.handle(.togglePreview)
        // The window, its editor and the chips are laid out first; the
        // chips ask for the reduced copies, whose sizes the menus show.
        try? await Task.sleep(for: .seconds(1))
        await compose.imageReductionsSettled()
        try? await Task.sleep(for: .milliseconds(300))
        let root: NSView? = NSApp.windows.first { window in
            window.isVisible && ImageSizeSnapshotSample.first(MarkdownEditor.MarkdownTextView.self, in: window.contentView) != nil
        }?.contentView
        switch state {
        case .menu, .ticked:
            guard
                let anchor = ImageSizeSnapshotSample.first(
                    MenuAnchorView.self, in: root, where: { $0.opener?.hasPrefix("chip-") == true }),
                let opener = anchor.opener, let original = compose.inlineImagePixelWidth(cid: cid),
                let attachment = compose.draft.attachments.first(where: { $0.inlineCid == cid })
            else {
                return
            }
            ImageSizeMenu.toggle(
                opener: opener, anchor: anchor, current: compose.inlineImageWidth(cid: cid), original: original,
                reduction: compose.imageReductionChoice(for: attachment),
                onChoose: { chosen in
                    compose.requestInlineImageWidth(chosen, cid: cid)
                },
                onToggleReduction: {
                    compose.toggleReducesFileSize(cid: cid)
                })
        case .attached, .attachedReduced:
            guard
                let anchor = ImageSizeSnapshotSample.first(
                    MenuAnchorView.self, in: root, where: { $0.opener?.hasPrefix("file-size-") == true }),
                let opener = anchor.opener, let attachment = compose.draft.attachments.last,
                let reduction = compose.imageReductionChoice(for: attachment)
            else {
                return
            }
            ImageFileSizeMenu.toggle(opener: opener, anchor: anchor, reduction: reduction) { reduced in
                compose.setReducesFileSize(reduced, attachment: attachment.id)
            }
        }
    }

    /// The frames' bar chart as a PNG, 2960 pixels wide, on a grained
    /// background so the file has a screenshot's weight.
    ///
    /// - Returns: The file's bytes, or `nil` when it cannot be drawn.
    static func chart() -> Data? {
        let width: Int = 2960
        let height: Int = 1380
        guard let context = canvas(width: width, height: height, base: (226, 234, 242), grain: 3) else {
            return nil
        }
        let heights: [CGFloat] = [460, 640, 540, 860, 720]
        for (index, barHeight) in heights.enumerated() {
            let color: CGColor =
                index == 3
                ? CGColor(srgbRed: 0.12, green: 0.48, blue: 0.64, alpha: 1) : CGColor(srgbRed: 0.72, green: 0.85, blue: 0.91, alpha: 1)
            context.setFillColor(color)
            context.fill(CGRect(x: 340 + CGFloat(index) * 470, y: 240, width: 320, height: barHeight))
        }
        context.setFillColor(CGColor(srgbRed: 0.72, green: 0.76, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 240, y: 232, width: 2480, height: 8))
        return file(context, as: .png, quality: nil)
    }

    /// A stand-in for a camera's photo: a JPEG, 4032 by 3024, of bands of
    /// colour with grain.
    ///
    /// - Returns: The file's bytes, or `nil` when it cannot be drawn.
    static func photo() -> Data? {
        guard let context = canvas(width: 4032, height: 3024, base: (70, 110, 140), grain: 5) else {
            return nil
        }
        let bands: [(CGFloat, CGColor)] = [
            (0.0, CGColor(srgbRed: 0.16, green: 0.25, blue: 0.3, alpha: 0.85)),
            (0.32, CGColor(srgbRed: 0.3, green: 0.47, blue: 0.52, alpha: 0.6)),
            (0.62, CGColor(srgbRed: 0.75, green: 0.84, blue: 0.9, alpha: 0.5)),
        ]
        for (start, color) in bands {
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 3024 * start, width: 4032, height: 3024 * 0.3))
        }
        return file(context, as: .jpeg, quality: 0.92)
    }

    /// A bitmap filled with a colour and a little deterministic grain.
    ///
    /// - Parameters:
    ///   - width: Pixels across.
    ///   - height: Pixels down.
    ///   - base: The colour (red, green, blue; 0 to 255).
    ///   - grain: How many of the low bits vary from pixel to pixel.
    /// - Returns: The drawing context, or `nil` when it cannot be made.
    private static func canvas(width: Int, height: Int, base: (UInt8, UInt8, UInt8), grain: UInt32) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let data = context.data
        else {
            return nil
        }
        let pixels: UnsafeMutablePointer<UInt8> = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var seed: UInt32 = 2041
        for index in 0..<(width * height) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise: UInt8 = UInt8(truncatingIfNeeded: seed >> (32 - grain))
            pixels[index * 4] = base.0 &+ noise
            pixels[index * 4 + 1] = base.1 &+ noise
            pixels[index * 4 + 2] = base.2 &+ noise
            pixels[index * 4 + 3] = 255
        }
        return context
    }

    /// Write a drawing as an image file.
    ///
    /// - Parameters:
    ///   - context: The drawing.
    ///   - type: The file type.
    ///   - quality: The JPEG quality; `nil` for a type without one.
    /// - Returns: The file's bytes, or `nil` when it cannot be written.
    private static func file(_ context: CGContext, as type: UTType, quality: Double?) -> Data? {
        let data: NSMutableData = NSMutableData()
        guard let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else {
            return nil
        }
        let properties: [CFString: Any] = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] } ?? [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
