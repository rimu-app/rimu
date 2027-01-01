import Foundation
import RimuCore
import UniformTypeIdentifiers

/// One file to add to a draft.
public struct IncomingFile: Sendable {
    /// The file name.
    public let filename: String
    /// The MIME type.
    public let mime: String
    /// The bytes.
    public let data: Data

    /// Create an incoming file.
    ///
    /// - Parameters:
    ///   - filename: The file name.
    ///   - mime: The MIME type.
    ///   - data: The bytes.
    public init(filename: String, mime: String, data: Data) {
        self.filename = filename
        self.mime = mime
        self.data = data
    }

    /// Read a file from disk (blocking; call off the main thread). A photo
    /// is read without the place it was taken (`PhotoLocation`); the file on
    /// disk is not changed.
    ///
    /// - Parameter url: The file.
    /// - Returns: The file with a MIME type from its extension.
    /// - Throws: Reading errors.
    public static func read(_ url: URL) throws -> IncomingFile {
        let data: Data = try Data(contentsOf: url)
        let type: UTType? = UTType(filenameExtension: url.pathExtension)
        return IncomingFile(
            filename: url.lastPathComponent,
            mime: type?.preferredMIMEType ?? "application/octet-stream",
            data: type?.conforms(to: .image) == true ? PhotoLocation.removed(from: data) : data
        )
    }
}

/// Attachments and inline images in compose.
///
/// Size guard: above 20 MB in total the bar warns (many servers refuse more);
/// a file that would take the total above 25 MB is refused with a message.
/// The total is of what is sent: an image set to "Reduce file size" counts
/// with its smaller copy once that is measured (`attachmentSendBytes`).
/// An inline image is a file with a content id; its text reference is
/// `![name](cid:<id>)`. Removing the image removes its references; deleting
/// the reference text leaves the file as a normal attachment, but undoing
/// the insertion of an image takes the image out too, and Redo puts it back
/// (`setInlineImages(cids:present:)`). The inline
/// images of a quoted original (`ComposeDraft.quoted`) are not listed in the
/// attachment rows and leave with it (`removeQuotedOriginal()`).
extension ComposeModel {
    /// Total size above which the bar warns.
    public static let warnBytes: Int = 20 * 1024 * 1024
    /// Total size above which files are refused.
    public static let maxBytes: Int = 25 * 1024 * 1024

    /// Add files as plain attachments.
    ///
    /// - Parameter files: The files.
    /// - Returns: `true` when added; `false` when refused by the size guard.
    @discardableResult
    public func attach(_ files: [IncomingFile]) -> Bool {
        guard acceptsEdits, admit(files) else {
            return false
        }
        draft.attachments += files.map { newAttachment($0, inlineCid: nil) }
        return true
    }

    /// Read files off the main thread and attach them.
    ///
    /// - Parameter urls: The files (from the open panel or a drop).
    public func attach(urls: [URL]) async {
        beginAddition()
        defer { endAddition() }
        do {
            let files: [IncomingFile] = try await Background.run { try urls.map(IncomingFile.read) }
            if await handOffEnded() {
                attach(files)
            }
        } catch {
            additionFailed("Could not read the file: \(error.localizedDescription)")
        }
    }

    /// Add an image to show inside the text, at Best fit.
    ///
    /// - Parameter image: The image file.
    /// - Returns: The Markdown reference to insert, with `{width=fit}`
    ///   after it, or `nil` when refused.
    public func addInlineImage(_ image: IncomingFile) -> String? {
        guard acceptsEdits, admit([image]) else {
            return nil
        }
        let cid: String = InlineImages.newContentID()
        draft.attachments.append(newAttachment(image, inlineCid: cid))
        // A new image starts at Best fit, so a large one does not fill the reader's window.
        return InlineImages.reference(name: (image.filename as NSString).deletingPathExtension, cid: cid)
            + InlineImages.widthSuffix(InlineImageSize.fit.width)
    }

    /// Add an image and ask the editor to insert its reference at the cursor
    /// (the image button; paste inserts directly).
    ///
    /// - Parameter image: The image file.
    public func insertInlineImage(_ image: IncomingFile) {
        if let reference = addInlineImage(image) {
            insertions.add(reference)
        }
    }

    /// Read image files off the main thread and insert them inline.
    ///
    /// - Parameter urls: The images.
    public func insertInlineImages(urls: [URL]) async {
        beginAddition()
        let place: UUID = insertions.reserve()
        defer {
            insertions.giveUp(place)
            endAddition()
        }
        do {
            let files: [IncomingFile] = try await Background.run { try urls.map(IncomingFile.read) }
            guard await handOffEnded() else {
                return
            }
            let references: [String] = files.compactMap(addInlineImage)
            if !references.isEmpty {
                insertions.fill(place, with: references.joined(separator: "\n"))
            }
        } catch {
            additionFailed("Could not read the image: \(error.localizedDescription)")
        }
    }

    /// Take files dropped on the editor (`drop(inline:attach:)`); they count
    /// as being added from here on.
    ///
    /// - Parameters:
    ///   - inline: The image files.
    ///   - attach: The other files.
    /// - Returns: `false` when the draft takes no edits now: the drop is refused.
    public func takeDrop(inline: [URL], attach urls: [URL]) -> Bool {
        guard acceptsEdits else {
            return false
        }
        beginAddition()
        Task {
            await drop(inline: inline, attach: urls)
            endAddition()
        }
        return true
    }

    /// Files dropped on the editor: images become inline images whose
    /// references the editor inserts at the cursor (placed at the drop
    /// position), the other files attachments.
    ///
    /// - Parameters:
    ///   - inline: The image files.
    ///   - attach: The other files.
    public func drop(inline: [URL], attach urls: [URL]) async {
        beginAddition()
        defer { endAddition() }
        if !inline.isEmpty {
            await insertInlineImages(urls: inline)
        }
        if !urls.isEmpty {
            await attach(urls: urls)
        }
    }

    /// Remove an attachment; an inline image also loses its references in the text.
    ///
    /// - Parameter id: The attachment.
    public func removeAttachment(_ id: UUID) {
        guard let index = draft.attachments.firstIndex(where: { $0.id == id }) else {
            return
        }
        var updated: ComposeDraft = draft
        let removed: ComposeAttachment = updated.attachments.remove(at: index)
        if let cid = removed.inlineCid {
            updated.markdown = InlineImages.removingReferences(to: cid, in: updated.markdown)
        }
        draft = updated
        refreshSizeNotice()
    }

    /// Follow the editor's Undo and Redo of an inline image insertion. Undo
    /// (`present` false) takes the images out of the draft's attachments and
    /// keeps them aside; Redo (`present` true) puts back the ones kept
    /// aside, after the other attachments. The text is the editor's to
    /// change. An image no longer in the draft (removed with its x) is left
    /// alone both ways, and nothing moves while the draft takes no edits.
    ///
    /// - Parameters:
    ///   - cids: The content ids of the inserted images.
    ///   - present: Whether the images belong in the draft after the step.
    public func setInlineImages(cids: [String], present: Bool) {
        guard acceptsEdits else {
            return
        }
        if present {
            let returning: [ComposeAttachment] = undoneInlineImages.filter { attachment in
                attachment.inlineCid.map(cids.contains) ?? false
            }
            guard !returning.isEmpty else {
                return
            }
            undoneInlineImages.removeAll { returning.contains($0) }
            draft.attachments += returning
        } else {
            let leaving: [ComposeAttachment] = draft.attachments.filter { attachment in
                attachment.inlineCid.map(cids.contains) ?? false
            }
            guard !leaving.isEmpty else {
                return
            }
            undoneInlineImages += leaving
            draft.attachments.removeAll { leaving.contains($0) }
        }
        refreshSizeNotice()
    }

    /// Drop the quoted original from the draft (the forwarded message kept
    /// as HTML): the draft then sends only its own text, and the inline
    /// images that only the original showed leave with it. Images the
    /// Markdown still references and plain attachments stay. A signature
    /// the account places at the very end would have been added after the
    /// original when sending ("Add signature" ticked); with the original
    /// gone it is written at the end of the text instead. Nothing happens when the draft has no quoted
    /// original, or takes no edits: the card then stays as the original does.
    public func removeQuotedOriginal() {
        guard acceptsEdits, draft.quoted != nil else {
            return
        }
        var remaining: ComposeDraft = draft.removingQuoted()
        if let account, addsSignature, account.hasSignature, account.signatureAtEnd {
            let block: String = ComposeDraft.signatureBlock(account.signature)
            if !remaining.markdown.contains(block) {
                remaining.markdown += block
            }
        }
        draft = remaining
        quotedRendering = nil
        refreshSizeNotice()
    }

    /// The image for a `rimu-cid:` request from the preview: only this
    /// draft's inline images are served.
    ///
    /// - Parameter cid: The content id.
    /// - Returns: The image, or `nil` when the draft has none with that id.
    public func inlineImage(cid: String) -> InlineImage? {
        guard let attachment = draft.attachments.first(where: { $0.inlineCid == cid }),
            attachment.mime.lowercased().hasPrefix("image/")
        else {
            return nil
        }
        return InlineImage(mime: attachment.mime, data: attachment.data)
    }

    /// Whether files fit the size guard; sets the notice either way. One
    /// about a file that could not be added stays until the user goes on.
    ///
    /// - Parameters:
    ///   - files: The files to add.
    ///   - replaced: The draft's attachments they take the place of.
    /// - Returns: `true` when they may be added.
    func admit(_ files: [IncomingFile], replacing replaced: Set<UUID> = []) -> Bool {
        let staying: [ComposeAttachment] = draft.attachments.filter { !replaced.contains($0.id) }
        let total: Int = sendBytes(of: staying) + files.reduce(0) { $0 + $1.data.count }
        guard total <= Self.maxBytes else {
            additionFailed(
                "Too large: attachments would total \(AttachmentFormatting.size(UInt64(total))); the limit is 25 MB.")
            return false
        }
        settleFailures()
        showSizeNotice(total: total)
        return true
    }

    /// Update the notice after a removal or a change of what is sent.
    func refreshSizeNotice() {
        settleFailures()
        showSizeNotice(total: attachmentSendBytes)
    }

    /// Show what could not be added and is not settled, else the size warning.
    ///
    /// - Parameter total: The size of the attachments, in bytes.
    private func showSizeNotice(total: Int) {
        let text: String? = failureText(since: settledFailures) ?? Self.sizeWarning(total: total)
        if text != attachmentNotice {
            attachmentNotice = text
        }
    }

    /// What the size warning starts with.
    static let sizeWarningStart: String = "Large message: "

    /// The warning for a total size, if above 20 MB.
    ///
    /// - Parameter total: Bytes.
    /// - Returns: The warning or `nil`.
    static func sizeWarning(total: Int) -> String? {
        total > warnBytes
            ? "\(sizeWarningStart)\(AttachmentFormatting.size(UInt64(total))). Some servers refuse more than 20 MB."
            : nil
    }
}
