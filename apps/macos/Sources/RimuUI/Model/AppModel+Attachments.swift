import Foundation
import RimuCore

/// What can be done with an attachment.
public enum AttachmentAction: Equatable, Sendable {
    /// Show it in Quick Look (safe types only).
    case preview
    /// Open it with its default app (safe types only).
    case open
}

/// Where an attachment comes from.
public enum AttachmentSource: Equatable, Sendable {
    /// A stored message (`attachment(messageId:index:)`).
    case message(UInt64)
    /// A message waiting in the Outbox (`outgoingAttachment(outboxId:index:)`).
    case outgoing(Int64)
}

/// Received attachments: Quick Look, Open, Save As and dragging out. Nothing opens by itself.
extension AppModel {
    /// Whether an attachment may only be saved (it can run code when opened).
    ///
    /// - Parameter attachment: The attachment.
    /// - Returns: `true` for risky types.
    public func attachmentIsSaveOnly(_ attachment: AttachmentInfo) -> Bool {
        RiskyFileTypes.isRisky(filename: attachment.filename, mime: attachment.mime)
    }

    /// Fetch an attachment's bytes off the main thread.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - index: The attachment's position in the message details.
    /// - Returns: The file.
    /// - Throws: The core's error, or `RimuError.NotFound` when there is none.
    public func fetchAttachment(messageID: UInt64, index: Int) async throws -> AttachmentFile {
        try await fetchAttachment(from: .message(messageID), index: index)
    }

    /// Fetch an attachment's bytes off the main thread, from a message or the Outbox.
    ///
    /// - Parameters:
    ///   - source: Where it comes from.
    ///   - index: The attachment's position.
    /// - Returns: The file.
    /// - Throws: The core's error, or `RimuError.NotFound` when there is none.
    public func fetchAttachment(from source: AttachmentSource, index: Int) async throws -> AttachmentFile {
        let service: MailService = self.service
        let position: UInt32 = UInt32(clamping: index)
        let file: AttachmentFile? = try await Background.run { () throws -> AttachmentFile? in
            switch source {
            case .message(let messageID):
                return try service.attachment(messageId: messageID, index: position)
            case .outgoing(let outboxID):
                return try service.outgoingAttachment(outboxId: outboxID, index: position)
            }
        }
        guard let file else {
            throw RimuError.NotFound(message: "the attachment is no longer in the message")
        }
        return file
    }

    /// Preview or open an attachment: write it to the session directory, then
    /// show it in Quick Look or hand it to its default app. Risky types are
    /// refused, judged both by the message's name and by the file as written;
    /// a file whose quarantine mark fails is removed and not handed on. A
    /// previewed file goes when Quick Look closes or shows another
    /// (`PreviewFiles`), an opened one when the app quits. Only the last
    /// preview asked for is shown, and none once Quick Look was closed. The
    /// main window shows Quick Look: without it no preview is written.
    ///
    /// - Parameters:
    ///   - action: Preview or open.
    ///   - messageID: The message.
    ///   - index: The attachment's position.
    /// - Returns: The written file, or `nil` when refused or failed (with a
    ///   notice), or when a preview was no longer wanted.
    @discardableResult
    public func perform(_ action: AttachmentAction, messageID: UInt64, index: Int) async -> URL? {
        await perform(action, from: .message(messageID), index: index)
    }

    /// Preview or open an attachment of a message or of the Outbox (see `perform(_:messageID:index:)`).
    ///
    /// - Parameters:
    ///   - action: Preview or open.
    ///   - source: Where it comes from.
    ///   - index: The attachment's position.
    /// - Returns: The written file, or `nil` when refused, failed or no longer wanted.
    @discardableResult
    public func perform(_ action: AttachmentAction, from source: AttachmentSource, index: Int) async -> URL? {
        let isWanted: @MainActor () -> Bool
        switch action {
        case .preview:
            guard hasMainWindow else {
                return nil
            }
            let previews: PreviewFiles = previewFiles
            let request: Int = previews.begin()
            isWanted = { previews.isWanted(request) }
        case .open:
            isWanted = { true }
        }
        do {
            let file: AttachmentFile = try await fetchAttachment(from: source, index: index)
            guard !RiskyFileTypes.isRisky(filename: file.filename, mime: file.mime) else {
                notice = RiskyFileTypes.explanation
                return nil
            }
            let session: AttachmentSession = attachmentSession
            let data: Data = file.data
            let name: String = file.filename
            let mime: String = file.mime
            let written: URL? = try await Background.run { () throws -> URL? in
                let url: URL = try session.write(data, filename: name)
                guard !RiskyFileTypes.isRisky(fileAt: url, mime: mime) else {
                    session.discard(url)
                    return nil
                }
                return url
            }
            guard let url = written else {
                notice = RiskyFileTypes.explanation
                return nil
            }
            guard isWanted() else {
                await Background.value { session.discard(url) }
                return nil
            }
            switch action {
            case .preview:
                showInQuickLook(url)
            case .open:
                openFile(url)
            }
            return url
        } catch {
            notice = "Could not open the attachment: \(ErrorText.describe(error))"
            return nil
        }
    }

    /// Save an attachment where the user chose (any type; nothing is opened).
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - index: The attachment's position.
    ///   - destination: The file the save panel returned.
    /// - Returns: Whether the file was written (a notice says why not).
    @discardableResult
    public func saveAttachment(messageID: UInt64, index: Int, to destination: URL) async -> Bool {
        await saveAttachment(from: .message(messageID), index: index, to: destination)
    }

    /// Save an attachment of a message or of the Outbox where the user chose
    /// (a save panel, or the place a dragged attachment was dropped), marked
    /// as downloaded. The file is written and marked beside the destination
    /// and only then moved over it, so when the mark cannot be set or does
    /// not take the save fails and an existing file there is left as it was.
    /// On a volume that provably cannot hold the mark the file is saved
    /// without it (see `AttachmentSession.saveMarked(_:to:stagingFolder:)`).
    ///
    /// - Parameters:
    ///   - source: Where it comes from.
    ///   - index: The attachment's position.
    ///   - destination: The file to write.
    /// - Returns: Whether the file was written (a notice says why not).
    @discardableResult
    public func saveAttachment(from source: AttachmentSource, index: Int, to destination: URL) async -> Bool {
        do {
            let file: AttachmentFile = try await fetchAttachment(from: source, index: index)
            let data: Data = file.data
            let session: AttachmentSession = attachmentSession
            _ = try await Background.run {
                try session.saveMarked(data, to: destination)
            }
            return true
        } catch {
            notice = "Could not save the attachment: \(ErrorText.describe(error))"
            return false
        }
    }

    /// Write an attachment to the session directory without showing or opening
    /// it, for apps that read a dragged file instead of asking for a promise.
    ///
    /// - Parameters:
    ///   - source: Where it comes from.
    ///   - index: The attachment's position.
    /// - Returns: The written file, or `nil` when it could not be read or written.
    public func stageAttachment(from source: AttachmentSource, index: Int) async -> URL? {
        do {
            let file: AttachmentFile = try await fetchAttachment(from: source, index: index)
            let session: AttachmentSession = attachmentSession
            let data: Data = file.data
            let name: String = file.filename.isEmpty ? "Untitled" : file.filename
            return try await Background.run { try session.write(data, filename: name) }
        } catch {
            return nil
        }
    }
}
