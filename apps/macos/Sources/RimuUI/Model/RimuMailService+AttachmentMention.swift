import Foundation
import RimuCore

/// The missing attachment check, forwarded to the core.
extension RimuMailService {
    /// Forwards to `Rimu.attachmentMention(subject:markdown:signature:)`.
    ///
    /// - Parameters:
    ///   - subject: The draft's subject.
    ///   - markdown: The text to read.
    ///   - signature: The sending account's signature, if any.
    /// - Returns: The attachment word found, or `nil`.
    public func attachmentMention(subject: String, markdown: String, signature: String?) -> String? {
        // Reads only the given strings, nothing from the store; callers
        // run it off the main thread.
        core.attachmentMention(subject: subject, markdown: markdown, signature: signature)
    }
}
