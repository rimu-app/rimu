import Foundation
import ShideCore

/// The editable state of a message being written.
///
/// Address fields are kept as typed (comma-separated) and parsed with
/// `AddressList` when sending. A seam for saved drafts and attachments.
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
    }

    /// A new, empty message from an account, starting with its signature.
    ///
    /// - Parameter account: The sending account.
    /// - Returns: The draft.
    public static func new(from account: AccountInfo) -> ComposeDraft {
        ComposeDraft(accountID: account.id, markdown: signatureBlock(account.signature))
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

    /// The draft as the core's record, with addresses parsed.
    ///
    /// - Returns: The record for `MailService.send(draft:)`.
    public func info() -> DraftInfo {
        DraftInfo(
            accountId: accountID,
            to: AddressList.parse(to).addresses,
            cc: AddressList.parse(cc).addresses,
            bcc: AddressList.parse(bcc).addresses,
            subject: subject,
            markdown: markdown,
            inReplyTo: inReplyTo
        )
    }
}
