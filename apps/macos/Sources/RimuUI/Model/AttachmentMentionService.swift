import Foundation

/// The core's check behind the missing attachment warning: whether the
/// user's own words say a file is attached.
public protocol AttachmentMentionService: AnyObject, Sendable {
    /// The attachment word the user wrote, if any. The core reads only the
    /// user's own text: it leaves out quoted lines, the attribution line
    /// above a quote, the `-- ` signature block and the targets of images
    /// and links, and ignores the subject of a reply or forward. Pure
    /// computation; it may still be called off the main thread like any
    /// other bridge call.
    ///
    /// - Parameters:
    ///   - subject: The draft's subject.
    ///   - markdown: The text to read (a quick reply passes only what the user typed).
    ///   - signature: The sending account's signature as written into the
    ///     draft, or `nil` when there is none (the core leaves it out).
    /// - Returns: The word found, as the user wrote it ("attached",
    ///   "Anhang"), or `nil` when the text mentions no attachment.
    func attachmentMention(subject: String, markdown: String, signature: String?) -> String?

    /// The text the user wrote in a draft, without quoted mail, the line
    /// above it, the signature and a forwarded message, by the same rules.
    /// Pure computation.
    ///
    /// - Parameters:
    ///   - markdown: The draft's text.
    ///   - signature: The account's signature as written into it, if any.
    /// - Returns: The user's own lines, without empty lines at either end.
    func ownMarkdown(markdown: String, signature: String?) -> String
}
