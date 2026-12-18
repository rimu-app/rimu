import AppKit
import ImageIO

/// What the editor shows of an inline image in its chip in the text (Figma
/// "Inline image token"): a small picture, the file's name and a line
/// about the file, and the image's own width for the size menu.
public struct InlineImageToken: Equatable {
    /// The image's own width in pixels.
    public let pixelWidth: Int
    /// The file's name.
    public let filename: String
    /// The line under the reference: "PNG · 186 KB · sent inline", or
    /// "Pasted image · 186 KB · sent inline" for a pasted image.
    public let detail: String
    /// A small picture of the image, when one could be made.
    public let thumbnail: NSImage?
    /// The image's "Reduce file size" choice, for the size menu; `nil`
    /// when the option is not offered for it.
    public var reduction: ImageReductionChoice? = nil

    /// What the line under the reference starts with for a pasted image, in
    /// place of the file's type.
    static let pasted: String = "Pasted image"
    /// What comes last in the line under the reference.
    static let sentInline: String = "sent inline"
    /// The longest side of the small picture, in pixels (the chip shows it 60 by 28 points).
    static let thumbnailPixels: Int = 240

    /// Describe an inline image of a draft.
    ///
    /// - Parameter attachment: The attachment.
    /// - Returns: The description, or `nil` when its bytes are not an image.
    public static func describing(_ attachment: ComposeAttachment) -> InlineImageToken? {
        guard let pixelWidth = InlineImagePixels.width(of: attachment.data) else {
            return nil
        }
        return InlineImageToken(
            pixelWidth: pixelWidth, filename: attachment.filename, detail: detail(of: attachment, reduction: nil),
            thumbnail: thumbnail(of: attachment.data))
    }

    /// The line under the reference: the file's type (or "Pasted image"),
    /// the size that is sent, "sent inline".
    ///
    /// - Parameters:
    ///   - attachment: The image.
    ///   - reduction: Its "Reduce file size" choice, if the option is offered.
    /// - Returns: The line, "PNG · 186 KB · sent inline".
    static func detail(of attachment: ComposeAttachment, reduction: ImageReductionChoice?) -> String {
        let sent: ImageReductionText.SentFile = ImageReductionText.sentFile(of: attachment, reduction: reduction)
        // A pasted image is known by the name pasting gives it, which a saved draft keeps.
        let meta: String =
            attachment.filename == InlineImages.pastedFilename
            ? "\(pasted) · \(AttachmentFormatting.size(UInt64(sent.bytes)))"
            : AttachmentFormatting.meta(mime: sent.mime, filename: sent.filename, size: UInt64(sent.bytes))
        return "\(meta) · \(sentInline)"
    }

    /// The same image with its "Reduce file size" choice: the line about
    /// the file gives the size that is sent.
    ///
    /// - Parameters:
    ///   - reduction: The choice, or `nil` when the option is not offered.
    ///   - attachment: The image.
    /// - Returns: The description to show.
    public func reducing(_ reduction: ImageReductionChoice?, of attachment: ComposeAttachment) -> InlineImageToken {
        InlineImageToken(
            pixelWidth: pixelWidth, filename: filename, detail: Self.detail(of: attachment, reduction: reduction),
            thumbnail: thumbnail, reduction: reduction)
    }

    /// A small picture of an image, turned the way the image is shown.
    ///
    /// - Parameter data: The image file's bytes.
    /// - Returns: The picture, or `nil` when the bytes are not an image.
    static func thumbnail(of data: Data) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else {
            return nil
        }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// The reference as the chip writes it: the Markdown with the file's
    /// name in place of the content id, `![Hours](hours.png){width=240}`.
    ///
    /// - Parameters:
    ///   - reference: The reference in the draft, a written width included.
    ///   - cid: The image's content id.
    /// - Returns: The text.
    public func title(reference: String, cid: String) -> String {
        reference.replacingOccurrences(of: "(cid:\(cid))", with: "(\(filename))")
    }
}
