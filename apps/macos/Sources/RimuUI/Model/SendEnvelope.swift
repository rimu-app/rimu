import Foundation

/// What a Send was pressed for: who it is from, who it goes to and the
/// message it answers or forwards. The account also decides how the
/// message is signed. Texts are compared byte for byte (`ExactText`): two
/// spellings of an accented letter are two addresses.
struct SendEnvelope: Equatable {
    /// The sending account.
    private let accountID: Int64
    /// The From address chosen; `nil` for the account's default.
    private let from: ExactText?
    /// The addresses in To, Cc and Bcc, and what is typed there and is not one yet.
    private let recipients: [[ExactText]]
    /// The message answered.
    private let inReplyTo: UInt64?
    /// The message forwarded.
    private let forwardOf: UInt64?

    /// The envelope of a draft as it is now. Finishing a typed address
    /// (it becomes a chip) does not change it.
    ///
    /// - Parameters:
    ///   - draft: The draft.
    ///   - forwardOf: The message a quick reply forwards, when the draft does not name it itself.
    init(_ draft: ComposeDraft, forwardOf: UInt64?) {
        accountID = draft.accountID
        from = draft.fromAddress.map(ExactText.init(text:))
        recipients = [draft.to, draft.cc, draft.bcc].flatMap { field in
            let parsed = AddressList.parse(field)
            return [parsed.addresses.map(ExactText.init(text:)), parsed.invalid.map(ExactText.init(text:))]
        }
        inReplyTo = draft.inReplyTo
        self.forwardOf = forwardOf ?? draft.forwardOf
    }
}
