import Foundation
import ShideCore

/// What can be done with an attachment.
public enum AttachmentAction: Equatable, Sendable {
    /// Show it in Quick Look (safe types only).
    case preview
    /// Open it with its default app (safe types only).
    case open
}

/// Received attachments: Quick Look, Open and Save As. Nothing opens by itself.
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
    /// - Throws: The core's error, or `ShideError.NotFound` when there is none.
    public func fetchAttachment(messageID: UInt64, index: Int) async throws -> AttachmentFile {
        let service: MailService = self.service
        let position: UInt32 = UInt32(clamping: index)
        let file: AttachmentFile? = try await Background.run {
            try service.attachment(messageId: messageID, index: position)
        }
        guard let file else {
            throw ShideError.NotFound(message: "the attachment is no longer in the message")
        }
        return file
    }

    /// Preview or open an attachment: write it to the session directory, then
    /// show it in Quick Look or hand it to its default app. Risky types are refused.
    ///
    /// - Parameters:
    ///   - action: Preview or open.
    ///   - messageID: The message.
    ///   - index: The attachment's position.
    /// - Returns: The written file, or `nil` when refused or failed (with a notice).
    @discardableResult
    public func perform(_ action: AttachmentAction, messageID: UInt64, index: Int) async -> URL? {
        do {
            let file: AttachmentFile = try await fetchAttachment(messageID: messageID, index: index)
            guard !RiskyFileTypes.isRisky(filename: file.filename, mime: file.mime) else {
                notice = RiskyFileTypes.explanation
                return nil
            }
            let session: AttachmentSession = attachmentSession
            let data: Data = file.data
            let name: String = file.filename
            let url: URL = try await Background.run { try session.write(data, filename: name) }
            switch action {
            case .preview:
                quickLookURL = url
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
    public func saveAttachment(messageID: UInt64, index: Int, to destination: URL) async {
        do {
            let file: AttachmentFile = try await fetchAttachment(messageID: messageID, index: index)
            let data: Data = file.data
            try await Background.run {
                try data.write(to: destination, options: [.atomic])
                AttachmentSession.markQuarantined(destination)
            }
        } catch {
            notice = "Could not save the attachment: \(ErrorText.describe(error))"
        }
    }
}
