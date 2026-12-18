import Foundation

/// The size of inline images in compose (see `InlineImageSize`).
extension ComposeModel {
    /// How wide an inline image of this draft is, in pixels. The answer is
    /// kept per image, so the file is looked at once.
    ///
    /// - Parameter cid: The image's content id.
    /// - Returns: The width, or `nil` when the draft has no image with that
    ///   id or its bytes cannot be read as an image.
    public func inlineImagePixelWidth(cid: String) -> Int? {
        guard let attachment = draft.attachments.first(where: { $0.inlineCid == cid }) else {
            return nil
        }
        if let known = inlineImagePixelWidths[attachment.id] {
            return known
        }
        let width: Int? = InlineImagePixels.width(of: attachment.data)
        inlineImagePixelWidths[attachment.id] = .some(width)
        return width
    }

    /// What the editor's chip shows of an inline image of this draft. The
    /// answer is kept per image, so the file is read once.
    ///
    /// - Parameter cid: The image's content id.
    /// - Returns: The description, or `nil` when the draft has no image
    ///   with that id or its bytes cannot be read as an image.
    public func inlineImageToken(cid: String) -> InlineImageToken? {
        guard let attachment = draft.attachments.first(where: { $0.inlineCid == cid }) else {
            return nil
        }
        if let known = inlineImageTokens[attachment.id] {
            return known
        }
        let token: InlineImageToken? = InlineImageToken.describing(attachment)
        inlineImageTokens[attachment.id] = .some(token)
        return token
    }

    /// What the editor's chip shows of an inline image of this draft, with
    /// its "Reduce file size" choice: the line about the file gives the
    /// size that is sent.
    ///
    /// - Parameter cid: The image's content id.
    /// - Returns: The description, or `nil` when the draft has no image
    ///   with that id or its bytes cannot be read as an image.
    public func inlineImageChip(cid: String) -> InlineImageToken? {
        guard let attachment = draft.attachments.first(where: { $0.inlineCid == cid }), let token = inlineImageToken(cid: cid)
        else {
            return nil
        }
        return token.reducing(imageReductionChoice(for: attachment), of: attachment)
    }

    /// The width written for an inline image in the draft's text.
    ///
    /// - Parameter cid: The image's content id.
    /// - Returns: The width, or `nil` when none is written (Original).
    public func inlineImageWidth(cid: String) -> InlineImageWidth? {
        InlineImages.width(of: cid, in: draft.markdown)
    }

    /// Ask the editor to give an inline image a width (the attachment
    /// chip's size menu). The editor writes it after the image's references
    /// as one edit that Undo takes back.
    ///
    /// - Parameters:
    ///   - width: The width, or `nil` for Original.
    ///   - cid: The image's content id.
    public func requestInlineImageWidth(_ width: InlineImageWidth?, cid: String) {
        imageSizeRequest = InlineImageSizeRequest(id: (imageSizeRequest?.id ?? 0) + 1, cid: cid, width: width)
    }
}
