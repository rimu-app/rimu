import Foundation
import ShideCore

/// The editable state of a message being written.
///
/// Address fields are kept as typed (comma-separated) and parsed with
/// `AddressList` when sending. Attachments travel with the draft; an image
/// shown inside the text has a content id referenced as `![name](cid:<id>)`.
public struct ComposeDraft: Equatable, Sendable {
    /// The sending account.
    public var accountID: Int64
    /// `To`, as typed.
    public var to: String
    /// `Cc`, as typed.
    public var cc: String
    /// `Bcc`, as typed.
    public var bcc: String
    /// The subject.
    public var subject: String
    /// The body in Markdown.
    public var markdown: String
    /// The message replied to, if any.
    public var inReplyTo: UInt64?
    /// The message forwarded, if any: the core files the sent forward in that
    /// message's conversation (its "Outgoing message" row).
    public var forwardOf: UInt64?
    /// Attached files and inline images, in the order added.
    public var attachments: [ComposeAttachment] = []
    /// The address to send from; `nil` sends from the account's default address.
    public var fromAddress: String?

    /// Create a draft.
    ///
    /// - Parameters:
    ///   - accountID: The sending account.
    ///   - to: `To` text.
    ///   - cc: `Cc` text.
    ///   - bcc: `Bcc` text.
    ///   - subject: The subject.
    ///   - markdown: The body.
    ///   - inReplyTo: The message replied to.
    public init(
        accountID: Int64,
        to: String = "",
        cc: String = "",
        bcc: String = "",
        subject: String = "",
        markdown: String = "",
        inReplyTo: UInt64? = nil
    ) {
        self.accountID = accountID
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.markdown = markdown
        self.inReplyTo = inReplyTo
    }

    /// A draft from the core (a reply draft), with addresses joined by ", ".
    ///
    /// - Parameter info: The core's draft.
    public init(info: DraftInfo) {
        self.init(
            accountID: info.accountId,
            to: info.to.joined(separator: ", "),
            cc: info.cc.joined(separator: ", "),
            bcc: info.bcc.joined(separator: ", "),
            subject: info.subject,
            markdown: info.markdown,
            inReplyTo: info.inReplyTo
        )
        forwardOf = info.forwardOf
        attachments = info.attachments.map(ComposeAttachment.init(file:))
        fromAddress = info.fromAddress
    }

    /// A new, empty message from an account, starting with its signature.
    ///
    /// - Parameter account: The sending account.
    /// - Returns: The draft.
    public static func new(from account: AccountInfo) -> ComposeDraft {
        ComposeDraft(accountID: account.id, markdown: signatureBlock(account.signature))
    }

    /// A reply or forward prepared by the core, with the account's signature
    /// placed above the quoted or forwarded text.
    ///
    /// The core's text starts with two empty lines (where the user types)
    /// followed by the original; the signature block goes between them.
    ///
    /// - Parameters:
    ///   - info: The core's reply or forward draft.
    ///   - signature: The sending account's signature in Markdown; may be empty.
    /// - Returns: The draft to open.
    public static func answering(_ info: DraftInfo, signature: String) -> ComposeDraft {
        var draft: ComposeDraft = ComposeDraft(info: info)
        draft.markdown = withSignature(signatureBlock(signature), above: draft.markdown)
        return draft
    }

    /// Put a signature block above the original text of a reply or forward.
    ///
    /// - Parameters:
    ///   - block: The block from `signatureBlock(_:)`; empty for no signature.
    ///   - text: The core's text: empty lines, then the original.
    /// - Returns: The text with the block between the typing space and the original.
    public static func withSignature(_ block: String, above text: String) -> String {
        guard !block.isEmpty else {
            return text
        }
        let original: Substring = text.drop(while: { $0.isNewline })
        return original.isEmpty ? block : "\(block)\n\n\(original)"
    }

    /// The text a signature adds to a new message: a blank line, a `-- ` line
    /// and the signature; empty when there is no signature.
    ///
    /// - Parameter signature: The account's signature in Markdown.
    /// - Returns: The block to append.
    public static func signatureBlock(_ signature: String) -> String {
        let trimmed: String = signature.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "" : "\n\n-- \n\(trimmed)"
    }

    /// The draft as the core's record, with addresses parsed (a forward names
    /// the forwarded message in `forwardOf`).
    ///
    /// - Returns: The record for `MailService.send(draft:)`.
    public func info() -> DraftInfo {
        DraftInfo(
            accountId: accountID,
            fromAddress: fromAddress,
            to: AddressList.parse(to).addresses,
            cc: AddressList.parse(cc).addresses,
            bcc: AddressList.parse(bcc).addresses,
            subject: subject,
            markdown: markdown,
            inReplyTo: inReplyTo,
            forwardOf: forwardOf,
            attachments: attachments.map { $0.file(referencedIn: markdown) }
        )
    }

    /// Total size of the attachments in bytes.
    public var attachmentBytes: Int {
        attachments.reduce(0) { $0 + $1.data.count }
    }
}

/// A file attached to a draft, or an image shown inside its text.
public struct ComposeAttachment: Equatable, Identifiable, Sendable {
    /// Identifies the row.
    public let id: UUID
    /// The file name the recipient sees.
    public var filename: String
    /// The MIME type.
    public var mime: String
    /// The bytes.
    public var data: Data
    /// The content id when added as an inline image; `nil` for a plain attachment.
    public var inlineCid: String?

    /// Create an attachment.
    ///
    /// - Parameters:
    ///   - filename: The file name.
    ///   - mime: The MIME type.
    ///   - data: The bytes.
    ///   - inlineCid: The content id for an inline image.
    public init(filename: String, mime: String, data: Data, inlineCid: String? = nil) {
        self.id = UUID()
        self.filename = filename
        self.mime = mime
        self.data = data
        self.inlineCid = inlineCid
    }

    /// An attachment from a loaded draft.
    ///
    /// - Parameter file: The core's file.
    public init(file: DraftFile) {
        self.init(filename: file.filename, mime: file.mime, data: file.data, inlineCid: file.inlineCid)
    }

    /// Whether the text shows this image (it has a content id that the
    /// Markdown references); otherwise it travels as a normal attachment.
    ///
    /// - Parameter markdown: The draft body.
    /// - Returns: `true` when shown inline.
    public func isShownInline(in markdown: String) -> Bool {
        guard let inlineCid else {
            return false
        }
        return InlineImages.references(in: markdown).contains(inlineCid)
    }

    /// The core's record; the content id is kept only while the text references it.
    ///
    /// - Parameter markdown: The draft body.
    /// - Returns: The file for `DraftInfo.attachments`.
    public func file(referencedIn markdown: String) -> DraftFile {
        DraftFile(filename: filename, mime: mime, data: data, inlineCid: isShownInline(in: markdown) ? inlineCid : nil)
    }
}

