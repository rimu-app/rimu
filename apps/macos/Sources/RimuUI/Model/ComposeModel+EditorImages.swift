import Foundation

/// The images in text that is copied and put in, in this draft or another one.
extension ComposeModel: EditorImages {
    /// The draft's inline images among some content ids.
    ///
    /// - Parameter cids: The content ids.
    /// - Returns: The images, as the draft has them now.
    func inlineImages(cids: [String]) -> [ComposeAttachment] {
        draft.attachments.filter { $0.inlineCid.map(cids.contains) ?? false }
    }

    /// Give the draft the images of a text that is about to be put in: the
    /// ones Undo took out of it, else copies kept with the text. A content id
    /// that neither has stays text, as when it is typed.
    ///
    /// - Parameters:
    ///   - cids: The content ids in the text.
    ///   - copies: Images copied with the text; they can be of another draft.
    /// - Returns: The content ids of the images added; `nil` when the draft
    ///   takes no edits now or the images are too large for it, which the notice says.
    func bringInlineImages(cids: [String], copies: [ComposeAttachment]) -> [String]? {
        guard acceptsEdits else {
            return nil
        }
        let present: Set<String> = Set(draft.attachments.compactMap(\.inlineCid))
        /// The images of a list that the text shows and the draft lacks.
        func missing(in images: [ComposeAttachment], except known: Set<String>) -> [ComposeAttachment] {
            images.filter { image in image.inlineCid.map { cids.contains($0) && !known.contains($0) } ?? false }
        }
        let undone: [ComposeAttachment] = missing(in: undoneInlineImages, except: present)
        let copied: [ComposeAttachment] = missing(in: copies, except: present.union(undone.compactMap(\.inlineCid)))
        let added: [ComposeAttachment] = undone + copied
        guard !added.isEmpty else {
            return []
        }
        guard admit(added.map { IncomingFile(filename: $0.filename, mime: $0.mime, data: $0.data) }) else {
            return nil
        }
        let ids: [String] = added.compactMap(\.inlineCid)
        setInlineImages(cids: ids, present: true)
        draft.attachments += copied
        refreshSizeNotice()
        return ids
    }
}
