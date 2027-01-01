import Foundation
import RimuCore

/// Text that equals other text only byte for byte. Swift's `String`
/// takes an accented letter typed as one character and the same letter
/// typed with a combining accent for equal; an address is one mailbox
/// or another by its bytes.
struct ExactText: Equatable, Sendable {
    /// The text.
    let text: String

    /// Whether two texts have the same UTF-8 bytes.
    ///
    /// - Parameters:
    ///   - one: A text.
    ///   - other: Another.
    /// - Returns: `true` when they are the same bytes.
    static func == (one: ExactText, other: ExactText) -> Bool {
        one.text.utf8.elementsEqual(other.text.utf8)
    }
}

/// The editable state of a message being written.
///
/// Address fields are kept as typed (comma-separated) and parsed with
/// `AddressList` when sending. Attachments travel with the draft; an image
/// shown inside the text has a content id referenced as `![name](cid:<id>)`.
/// A forward of an HTML message carries the original apart from the Markdown
/// (`quoted`); its inline images are attachments the quoted HTML references.
public struct ComposeDraft: Equatable, Sendable {
    /// The sending account.
    public var accountID: Int64
    /// `To`, as typed.
    public var to: String {
        get { toText.text }
        set { toText = ExactText(text: newValue) }
    }
    /// `Cc`, as typed.
    public var cc: String {
        get { ccText.text }
        set { ccText = ExactText(text: newValue) }
    }
    /// `Bcc`, as typed.
    public var bcc: String {
        get { bccText.text }
        set { bccText = ExactText(text: newValue) }
    }
    /// The subject.
    public var subject: String {
        get { subjectText.text }
        set { subjectText = ExactText(text: newValue) }
    }
    /// The body in Markdown.
    public var markdown: String {
        get { markdownText.text }
        set { markdownText = ExactText(text: newValue) }
    }
    // What the user typed, kept so that two drafts are equal only when
    // their text is the same bytes: the core stores and sends bytes, so
    // a change Swift's own `==` does not see (an accented letter typed
    // another way) is still a change to save.
    /// `To`.
    private var toText: ExactText
    /// `Cc`.
    private var ccText: ExactText
    /// `Bcc`.
    private var bccText: ExactText
    /// The subject.
    private var subjectText: ExactText
    /// The body.
    private var markdownText: ExactText
    /// The message replied to, if any.
    public var inReplyTo: UInt64?
    /// The message forwarded, if any: the core files the sent forward in that
    /// message's conversation (its "Outgoing message" row).
    public var forwardOf: UInt64?
    /// Attached files and inline images, in the order added.
    public var attachments: [ComposeAttachment] = []
    /// The address to send from; `nil` sends from the account's default address.
    public var fromAddress: String? {
        get { from?.text }
        set { from = newValue.map(ExactText.init(text:)) }
    }
    /// The address to send from, compared by its bytes like the text
    /// above: a change between two spellings of an accented letter is
    /// another mailbox, and a change of the draft.
    private var from: ExactText?
    /// The forwarded original kept as HTML (with its plain-text counterpart),
    /// sent after the Markdown; `nil` when the draft quotes nothing that way.
    public var quoted: QuotedOriginal?
    /// Whether the message is sent with the sending account's signature
    /// (its "Add signature" checkbox); `nil` until the choice is made, which
    /// a compose model does from the account's switch for the kind of mail
    /// (`ComposeModel.choosingSignature`).
    public var addsSignature: Bool?
    /// Whether the message answered or forwarded was encrypted: without
    /// `quoted` its original was left out, with it the original goes out
    /// too, unencrypted unless `encrypts` is on.
    public var answersEncrypted: Bool = false
    /// Whether the message is encrypted when it is sent: the lock after the
    /// From address is closed (`ComposeModel+Encryption`).
    public var encrypts: Bool = false
    /// Whether the text, subject or files may hold parts of an encrypted
    /// original that nothing tells apart from what the user added: the lock
    /// is then opened only after the user was asked to check them
    /// (`ComposeModel.openLock`). With an open lock it is one whose original
    /// was taken out without knowing its files: they do not go to another
    /// answer unasked (`QuickReplyModel.approvesFiles`).
    public var mayHoldOriginal: Bool = false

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
        self.toText = ExactText(text: to)
        self.ccText = ExactText(text: cc)
        self.bccText = ExactText(text: bcc)
        self.subjectText = ExactText(text: subject)
        self.markdownText = ExactText(text: markdown)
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
        quoted = info.quoted
        addsSignature = info.addsSignature
        answersEncrypted = info.answersEncrypted
        encrypts = info.encrypt
        mayHoldOriginal = info.mayHoldOriginal
    }

    /// A new, empty message from an account, starting with its signature
    /// when the account signs new mail.
    ///
    /// - Parameter account: The sending account.
    /// - Returns: The draft.
    public static func new(from account: AccountInfo) -> ComposeDraft {
        ComposeDraft(accountID: account.id, markdown: signatureBlock(account.draftSignature(for: .new).text))
    }

    /// A reply or forward prepared by the core, with the account's signature
    /// in its place.
    ///
    /// The core's text starts with two empty lines (where the user types)
    /// followed by the original; the signature block goes between them, or
    /// after the original when the account places it at the very end.
    ///
    /// - Parameters:
    ///   - info: The core's reply or forward draft.
    ///   - signature: What to write for the sending account's signature
    ///     (`AccountInfo.draftSignature(for:)`).
    /// - Returns: The draft to open.
    public static func answering(_ info: DraftInfo, signature: DraftSignature) -> ComposeDraft {
        var draft: ComposeDraft = ComposeDraft(info: info)
        draft.markdown = placing(signature, in: draft.markdown)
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
            attachments: attachments.map { $0.file(referencedIn: markdown, quotedHTML: quoted?.html) },
            quoted: quoted,
            addsSignature: addsSignature,
            answersEncrypted: answersEncrypted,
            encrypt: encrypts,
            mayHoldOriginal: mayHoldOriginal
        )
    }

    /// Whether there is nothing in the draft that a person wrote or added: no
    /// recipient, subject or text (spaces and empty lines do not count), no
    /// file, and no quoted original.
    var holdsNothing: Bool {
        let texts: [String] = [to, cc, bcc, subject, markdown]
        return texts.allSatisfy { $0.allSatisfy(\.isWhitespace) } && attachments.isEmpty && quoted == nil
    }

    /// Whether an attachment is an image shown inside the message: its
    /// content id is referenced by the Markdown or by the quoted original.
    ///
    /// - Parameter attachment: One of the draft's attachments.
    /// - Returns: `true` when shown inline.
    public func showsInline(_ attachment: ComposeAttachment) -> Bool {
        attachment.isShownInline(in: markdown) || attachment.isShown(inQuoted: quoted?.html)
    }

    /// The attachments the attachment rows list: all but the images that
    /// only the quoted original shows (they belong to the original, not to
    /// the files the user attached). An image the Markdown references too is listed.
    public var listedAttachments: [ComposeAttachment] {
        attachments.filter { !isOnlyInQuoted($0) }
    }

    /// The draft without its quoted original: `quoted` is `nil` and the
    /// inline images only the quoted HTML referenced are gone (ones the
    /// Markdown still references, and plain attachments, stay).
    ///
    /// - Returns: The draft to continue with.
    public func removingQuoted() -> ComposeDraft {
        var draft: ComposeDraft = self
        draft.attachments = listedAttachments
        draft.quoted = nil
        return draft
    }

    /// Whether an attachment is shown by the quoted original and not by the Markdown.
    ///
    /// - Parameter attachment: One of the draft's attachments.
    /// - Returns: `true` when only the quoted HTML references it.
    private func isOnlyInQuoted(_ attachment: ComposeAttachment) -> Bool {
        attachment.isShown(inQuoted: quoted?.html) && !attachment.isShownInline(in: markdown)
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
    /// Whether the image is sent as a smaller copy ("Reduce file size");
    /// `data` stays the original file. Means nothing for a file that
    /// cannot be reduced (see `ImageReducer`).
    public var reducesFileSize: Bool

    /// Create an attachment.
    ///
    /// - Parameters:
    ///   - filename: The file name.
    ///   - mime: The MIME type.
    ///   - data: The bytes.
    ///   - inlineCid: The content id for an inline image.
    ///   - reducesFileSize: Whether it is sent as a smaller copy; off unless given.
    public init(filename: String, mime: String, data: Data, inlineCid: String? = nil, reducesFileSize: Bool = false) {
        self.id = UUID()
        self.filename = filename
        self.mime = mime
        self.data = data
        self.inlineCid = inlineCid
        self.reducesFileSize = reducesFileSize
    }

    /// An attachment from a loaded draft.
    ///
    /// - Parameter file: The core's file.
    public init(file: DraftFile) {
        self.init(
            filename: file.filename, mime: file.mime, data: file.data, inlineCid: file.inlineCid,
            reducesFileSize: file.reduceFileSize)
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

    /// Whether the quoted original shows this image (it has a content id
    /// that the quoted HTML references; see `QuotedInlineImages`).
    ///
    /// - Parameter html: The draft's quoted HTML; `nil` when it has none.
    /// - Returns: `true` when shown inside the quoted original.
    public func isShown(inQuoted html: String?) -> Bool {
        guard let inlineCid, let html else {
            return false
        }
        return QuotedInlineImages.references(inlineCid, in: html)
    }

    /// The core's record; the content id is kept only while the text or the
    /// quoted original references it.
    ///
    /// - Parameters:
    ///   - markdown: The draft body.
    ///   - html: The draft's quoted HTML; `nil` when it has none.
    /// - Returns: The file for `DraftInfo.attachments`.
    public func file(referencedIn markdown: String, quotedHTML html: String? = nil) -> DraftFile {
        let inline: Bool = isShownInline(in: markdown) || isShown(inQuoted: html)
        return DraftFile(
            filename: filename, mime: mime, data: data, inlineCid: inline ? inlineCid : nil, reduceFileSize: reducesFileSize)
    }
}

