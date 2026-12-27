import AppKit

/// The draft whose text an editor changes: it holds the files of the images in the text.
@MainActor
protocol EditorImages: AnyObject {
    /// The draft's inline images among some content ids.
    ///
    /// - Parameter cids: The content ids.
    /// - Returns: The images.
    func inlineImages(cids: [String]) -> [ComposeAttachment]

    /// Give the draft the images of a text that is about to be put in.
    ///
    /// - Parameters:
    ///   - cids: The content ids in the text.
    ///   - copies: Images copied with the text; they can be of another draft.
    /// - Returns: The content ids of the images it did not have before;
    ///   `nil` when it cannot take them, so that the text is not put in either.
    func bringInlineImages(cids: [String], copies: [ComposeAttachment]) -> [String]?
}

/// The images in the texts that were copied or dragged last, for a paste into
/// any message. A pasteboard has only their references.
@MainActor
final class CopiedImages {
    /// The one the app's editors share.
    static let shared: CopiedImages = CopiedImages()

    /// How many pasteboards are remembered: the clipboard, the one of drags,
    /// and those of a service or two, which get a new name each time.
    private static let limit: Int = 4

    /// The images by pasteboard, the one written last at the end. Their draft
    /// can be gone, or without them, when the text is pasted.
    private var kept: [(pasteboard: NSPasteboard.Name, images: [ComposeAttachment])] = []

    /// Keep the images of a text that was written to a pasteboard, in place
    /// of those of the text before.
    ///
    /// - Parameters:
    ///   - images: The images; empty for a text without any.
    ///   - pasteboard: The pasteboard.
    func keep(_ images: [ComposeAttachment], of pasteboard: NSPasteboard) {
        kept.removeAll { $0.pasteboard == pasteboard.name }
        if !images.isEmpty {
            kept = kept.suffix(Self.limit - 1) + [(pasteboard.name, images)]
        }
    }

    /// The images of the text the app wrote to a pasteboard last.
    ///
    /// - Parameter pasteboard: The pasteboard.
    /// - Returns: The images; empty when it had none.
    func images(of pasteboard: NSPasteboard) -> [ComposeAttachment] {
        kept.first { $0.pasteboard == pasteboard.name }?.images ?? []
    }
}

/// Copying, cutting, dragging and pasting text with inline images. Menus,
/// keys and drags all come through these two.
extension MarkdownEditor.MarkdownTextView {
    /// Write the selection to a pasteboard, and keep the images in it.
    ///
    /// - Parameters:
    ///   - pboard: The pasteboard.
    ///   - types: The types to write.
    /// - Returns: Whether it was written.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard super.writeSelection(to: pboard, types: types) else {
            return false
        }
        let cids: [String] = InlineImages.references(in: (string as NSString).substring(with: selectedRange()))
        CopiedImages.shared.keep(images?.inlineImages(cids: cids) ?? [], of: pboard)
        return true
    }

    /// Read a pasteboard into the selection. The images in a text that the
    /// draft does not have come with it, in one step to undo; a text whose
    /// images the draft cannot take is not put in.
    ///
    /// - Parameters:
    ///   - pboard: The pasteboard.
    ///   - type: The type to read.
    /// - Returns: Whether it was read.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let cids: [String] = pboard.string(forType: type).map(InlineImages.references(in:)) ?? []
        guard !cids.isEmpty, let images else {
            return super.readSelection(from: pboard, type: type)
        }
        guard let brought = images.bringInlineImages(cids: cids, copies: CopiedImages.shared.images(of: pboard)) else {
            return false
        }
        guard !brought.isEmpty else {
            return super.readSelection(from: pboard, type: type)
        }
        breakUndoCoalescing()
        undoManager?.beginUndoGrouping()
        let isRead: Bool = super.readSelection(from: pboard, type: type)
        if isRead {
            registerInlineImagesUndo(cids: brought, present: false)
        } else {
            onInlineImagesUndo?(brought, false)
        }
        undoManager?.endUndoGrouping()
        breakUndoCoalescing()
        return isRead
    }
}
