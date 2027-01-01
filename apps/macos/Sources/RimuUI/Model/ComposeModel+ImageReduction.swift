import Foundation
import RimuCore

/// Names one measured reduction: an image at a limit.
public struct ImageReductionKey: Hashable, Sendable {
    /// The attachment's id.
    public let attachment: UUID
    /// How far the image is scaled down.
    public let limit: ImageReductionLimit

    /// Create a key.
    ///
    /// - Parameters:
    ///   - attachment: The attachment's id.
    ///   - limit: How far the image is scaled down.
    public init(attachment: UUID, limit: ImageReductionLimit) {
        self.attachment = attachment
        self.limit = limit
    }
}

/// "Reduce file size" for the images of a draft (Figma section 47).
///
/// The choice is per image and kept with the draft
/// (`ComposeAttachment.reducesFileSize`); the draft always holds the
/// original file. What is sent, and what the size guard counts, is the
/// smaller copy `ImageReducer` makes: scaled to twice the shown width of
/// an image shown in the text at a width in pixels, to 2000 pixels on the
/// longer side otherwise. Copies are made off the main thread, once per
/// image and limit, and their real sizes are what the chips and menus
/// show; until a copy is made no size is shown. A copy that is not
/// smaller is not used: the original is sent.
extension ComposeModel {
    /// The attachment a new file becomes. This is the one place where a
    /// new image's "Reduce file size" choice is decided: on when the app's
    /// preference says so (`reducesNewImages`) and the file can be
    /// reduced, off otherwise.
    ///
    /// - Parameters:
    ///   - file: The file being added.
    ///   - inlineCid: Its content id when it is shown in the text.
    /// - Returns: The attachment to add to the draft.
    func newAttachment(_ file: IncomingFile, inlineCid: String?) -> ComposeAttachment {
        let reduces: Bool = reducesNewImages() && Self.isImage(file.mime) && ImageReducer.offers(file.data)
        return ComposeAttachment(
            filename: file.filename, mime: file.mime, data: file.data, inlineCid: inlineCid, reducesFileSize: reduces)
    }

    /// Whether a MIME type is an image's.
    ///
    /// - Parameter mime: The MIME type, any case.
    /// - Returns: `true` for `image/…`.
    static func isImage(_ mime: String) -> Bool {
        mime.lowercased().hasPrefix("image/")
    }

    /// Whether "Reduce file size" is offered for an attachment: a still
    /// image that can be reduced. The answer is kept per attachment, so
    /// the file's header is read once.
    ///
    /// - Parameter attachment: One of the draft's attachments.
    /// - Returns: `true` when the option is offered.
    public func offersImageReduction(_ attachment: ComposeAttachment) -> Bool {
        if let known = imageReductionOffers[attachment.id] {
            return known
        }
        let offered: Bool = Self.isImage(attachment.mime) && ImageReducer.offers(attachment.data)
        imageReductionOffers[attachment.id] = offered
        return offered
    }

    /// How far an attachment is scaled down when it is reduced.
    ///
    /// - Parameter attachment: One of the draft's attachments.
    /// - Returns: The limit for its shown width when the text shows it,
    ///   the attached image's limit otherwise.
    public func imageReductionLimit(for attachment: ComposeAttachment) -> ImageReductionLimit {
        guard let cid = attachment.inlineCid, attachment.isShownInline(in: draft.markdown) else {
            return .attached
        }
        return .shown(width: inlineImageWidth(cid: cid))
    }

    /// The "Reduce file size" choice of an attachment, as its chip and
    /// menu show it. Asking starts making the reduced copy when it has not
    /// been made for the image's present limit.
    ///
    /// - Parameter attachment: One of the draft's attachments.
    /// - Returns: The choice, or `nil` when the option is not offered.
    public func imageReductionChoice(for attachment: ComposeAttachment) -> ImageReductionChoice? {
        guard offersImageReduction(attachment) else {
            return nil
        }
        let key: ImageReductionKey = ImageReductionKey(attachment: attachment.id, limit: imageReductionLimit(for: attachment))
        let measure: ImageReductionChoice.Measure
        switch imageReductions[key] {
        case nil:
            measureReduction(of: attachment, key: key)
            measure = .measuring
        case .unsupported:
            // The header promised an image the Mac then could not read.
            return nil
        case .noSaving:
            measure = .noSaving
        case .reduced(let copy):
            measure = .reduced(bytes: copy.data.count, format: copy.format)
        }
        return ImageReductionChoice(isChosen: attachment.reducesFileSize, originalBytes: attachment.data.count, measure: measure)
    }

    /// Choose whether an image is sent reduced.
    ///
    /// - Parameters:
    ///   - on: The wanted state.
    ///   - id: The attachment.
    public func setReducesFileSize(_ on: Bool, attachment id: UUID) {
        guard let index = draft.attachments.firstIndex(where: { $0.id == id }), draft.attachments[index].reducesFileSize != on
        else {
            return
        }
        draft.attachments[index].reducesFileSize = on
        imageReductionRevision += 1
        refreshSizeNoticeQuietly()
    }

    /// Turn "Reduce file size" on for an image shown in the text, or off
    /// when it is on (the menu line).
    ///
    /// - Parameter cid: The image's content id.
    public func toggleReducesFileSize(cid: String) {
        guard let attachment = draft.attachments.first(where: { $0.inlineCid == cid }) else {
            return
        }
        setReducesFileSize(!attachment.reducesFileSize, attachment: attachment.id)
    }

    /// The total size of the attachments as they are sent, in bytes: an
    /// image set to "Reduce file size" counts with its smaller copy once
    /// that is measured, every other file with its own size.
    public var attachmentSendBytes: Int {
        sendBytes(of: draft.attachments)
    }

    /// The total size some of the draft's attachments are sent with (see `attachmentSendBytes`).
    ///
    /// - Parameter attachments: The attachments.
    /// - Returns: The bytes.
    func sendBytes(of attachments: [ComposeAttachment]) -> Int {
        attachments.reduce(0) { total, attachment in
            total + sentBytes(of: attachment)
        }
    }

    /// The size an attachment is sent with, as far as it is known now.
    ///
    /// - Parameter attachment: One of the draft's attachments.
    /// - Returns: The measured smaller copy's size for an image sent
    ///   reduced, the file's own size otherwise.
    private func sentBytes(of attachment: ComposeAttachment) -> Int {
        guard attachment.reducesFileSize, offersImageReduction(attachment) else {
            return attachment.data.count
        }
        let key: ImageReductionKey = ImageReductionKey(attachment: attachment.id, limit: imageReductionLimit(for: attachment))
        switch imageReductions[key] {
        case .reduced(let copy):
            return copy.data.count
        case .unsupported, .noSaving, nil:
            return attachment.data.count
        }
    }

    /// The draft's files as they are sent: an image set to "Reduce file
    /// size" as its smaller copy (made now when it was not made yet),
    /// under the new type's name and MIME type when the type changed;
    /// every other file as it is. A copy that is not smaller, or cannot be
    /// made, leaves the original. A copy names the image it was made of
    /// (`DraftFile.original`), which the core keeps until the message was
    /// sent and gives back with the draft when it is taken back.
    ///
    /// - Returns: The files for the record that is sent.
    public func sendingFiles() async -> [DraftFile] {
        let markdown: String = draft.markdown
        let quoted: String? = draft.quoted?.html
        var files: [DraftFile] = []
        for attachment in draft.attachments {
            var file: DraftFile = attachment.file(referencedIn: markdown, quotedHTML: quoted)
            if attachment.reducesFileSize, offersImageReduction(attachment) {
                switch await measuredReduction(of: attachment) {
                case .reduced(let copy):
                    file.original = OriginalFile(filename: file.filename, mime: file.mime, data: file.data)
                    file.filename = copy.filename(for: attachment.filename)
                    file.mime = copy.format.mime
                    file.data = copy.data
                case .unsupported, .noSaving:
                    break
                }
            }
            files.append(file)
        }
        return files
    }

    /// What reducing an attachment at its present limit comes to, waiting
    /// for the copy when it is still being made.
    ///
    /// - Parameter attachment: One of the draft's attachments.
    /// - Returns: The outcome.
    public func measuredReduction(of attachment: ComposeAttachment) async -> ImageReductionOutcome {
        let key: ImageReductionKey = ImageReductionKey(attachment: attachment.id, limit: imageReductionLimit(for: attachment))
        if let known = imageReductions[key] {
            return known
        }
        return await measureReduction(of: attachment, key: key).value
    }

    /// Wait until every reduced copy being made is made (for tests and
    /// snapshot runs).
    public func imageReductionsSettled() async {
        while let task = imageReductionTasks.values.first {
            _ = await task.value
        }
    }

    /// Make the reduced copy of an attachment off the main thread, unless
    /// it is being made already.
    ///
    /// - Parameters:
    ///   - attachment: The attachment.
    ///   - key: The attachment at its limit.
    /// - Returns: The task that ends with the outcome, recorded in `imageReductions`.
    @discardableResult
    private func measureReduction(of attachment: ComposeAttachment, key: ImageReductionKey) -> Task<ImageReductionOutcome, Never> {
        if let running = imageReductionTasks[key] {
            return running
        }
        let data: Data = attachment.data
        let task: Task<ImageReductionOutcome, Never> = Task { @MainActor [weak self] in
            let outcome: ImageReductionOutcome = await Background.value { ImageReducer.reduce(data, limit: key.limit) }
            self?.reductionMeasured(outcome, key: key)
            return outcome
        }
        imageReductionTasks[key] = task
        return task
    }

    /// Record a measured reduction, forget those of images that left the
    /// draft, and bring the size warning in line.
    ///
    /// - Parameters:
    ///   - outcome: What reducing came to.
    ///   - key: The attachment at its limit.
    private func reductionMeasured(_ outcome: ImageReductionOutcome, key: ImageReductionKey) {
        imageReductionTasks[key] = nil
        let present: Set<UUID> = Set((draft.attachments + undoneInlineImages).map(\.id))
        var reductions: [ImageReductionKey: ImageReductionOutcome] = imageReductions.filter { present.contains($0.key.attachment) }
        if present.contains(key.attachment) {
            reductions[key] = outcome
        }
        imageReductions = reductions
        imageReductionRevision += 1
        refreshSizeNoticeQuietly()
    }

    /// Bring the size warning in line with what is sent, leaving any other
    /// note about attachments (a refused file, a file that could not be
    /// read) in place.
    private func refreshSizeNoticeQuietly() {
        if attachmentNotice == nil || attachmentNotice?.hasPrefix(Self.sizeWarningStart) == true {
            refreshSizeNotice()
        }
    }
}
