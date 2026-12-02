import Foundation
import UniformTypeIdentifiers

/// One attachment being dragged out of the window: where it comes from and
/// what the dropped file is called.
public struct AttachmentDragItem: Equatable, Sendable {
    /// The message or Outbox entry it belongs to.
    public let source: AttachmentSource
    /// Its position among that message's attachments.
    public let index: Int
    /// The name from the message (untrusted, may be empty).
    public let filename: String
    /// The MIME type from the message (may be empty).
    public let mime: String

    /// Describe a dragged attachment.
    ///
    /// - Parameters:
    ///   - source: The message or Outbox entry.
    ///   - index: The attachment's position.
    ///   - filename: The name from the message.
    ///   - mime: The MIME type from the message.
    public init(source: AttachmentSource, index: Int, filename: String, mime: String) {
        self.source = source
        self.index = index
        self.filename = filename
        self.mime = mime
    }

    /// The dropped file's name: the attachment's name made safe (see
    /// `AttachmentSession.sanitizedName`), or "Untitled" when it has none.
    public var fileName: String {
        AttachmentSession.sanitizedName(filename.isEmpty ? "Untitled" : filename)
    }

    /// The uniform type identifier the drag announces: from the name's
    /// extension, else from the MIME type, else plain data.
    public var typeIdentifier: String {
        let ext: String = (fileName as NSString).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            return type.identifier
        }
        if !mime.isEmpty, let type = UTType(mimeType: mime) {
            return type.identifier
        }
        return UTType.data.identifier
    }
}
