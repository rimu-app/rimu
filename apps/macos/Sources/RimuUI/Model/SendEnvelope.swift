import Foundation
import RimuCore

/// What a Send was pressed for: who it is from, who it goes to and the
/// message it answers or forwards. Texts are compared byte for byte (`ExactText`): two
/// spellings of an accented letter are two addresses.
struct SendEnvelope: Equatable, Sendable {
    /// The sending account.
    private let accountID: Int64
    /// The address shown after "From": the one chosen, else the account's
    /// default at that moment.
    private let from: ExactText?
    /// The addresses in To, Cc and Bcc, and what is typed there and is not one yet.
    private let recipients: [[ExactText]]
    /// The message answered.
    private let inReplyTo: UInt64?
    /// The message forwarded.
    private let forwardOf: UInt64?
    /// Whether the lock is closed: a message is never queued with another
    /// lock than the one shown when Send was pressed.
    private let encrypts: Bool

    /// The envelope of a draft as it is now. Finishing a typed address
    /// (it becomes a chip) does not change it.
    ///
    /// - Parameters:
    ///   - draft: The draft.
    ///   - from: The address the draft sends from now.
    ///   - forwardOf: The message a quick reply forwards, when the draft does not name it itself.
    init(_ draft: ComposeDraft, from: String?, forwardOf: UInt64?) {
        accountID = draft.accountID
        self.from = from.map(ExactText.init(text:))
        recipients = [draft.to, draft.cc, draft.bcc].flatMap { field in
            let parsed = AddressList.parse(field)
            return [parsed.addresses.map(ExactText.init(text:)), parsed.invalid.map(ExactText.init(text:))]
        }
        inReplyTo = draft.inReplyTo
        self.forwardOf = forwardOf ?? draft.forwardOf
        encrypts = draft.encrypts
    }
}

/// What an editor showed when Send was pressed, taken at the button, the
/// key or the choice of a time: the send's own task runs later.
public struct SendPress: Sendable {
    /// Who the message is from and goes to.
    let envelope: SendEnvelope
    /// The sender the core is held to: the address and the signed mark
    /// (without a mark the account's setting decides). `nil` when the
    /// account is gone.
    let sender: ShownSender?
    /// How many files could not be added by then (`ComposeModel.failedAdditions`).
    let failedAdditions: Int
}
