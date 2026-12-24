import Foundation
import RimuCore

/// A kind of mail the user writes, as far as the signature is concerned.
public enum DraftKind: CaseIterable, Sendable {
    /// A new message.
    case new
    /// A reply (to the sender or to everyone).
    case reply
    /// A forward.
    case forward

    /// The kind whose text a draft's text is laid out as, for writing the
    /// signature into it. A reply that carries its original apart from the
    /// text has no quote in its text, as a forward: its text is laid out as
    /// a forward's. A forward without its original (one of encrypted mail, or
    /// one whose original was removed) has nothing the core could add the
    /// signature after: its text holds it, as a reply's does.
    ///
    /// - Parameter originalApart: Whether the draft carries a quoted
    ///   original apart from its text (`ComposeDraft.quoted`).
    /// - Returns: The kind to place the signature by.
    public func layout(originalApart: Bool) -> DraftKind {
        switch self {
        case .new:
            return .new
        case .reply, .forward:
            return originalApart ? .forward : .reply
        }
    }
}

/// What the editor writes into a draft for the sending account's signature.
public struct DraftSignature: Equatable, Sendable {
    /// The signature in Markdown; empty when the editor writes none.
    public var text: String
    /// Where it goes in a reply or forward.
    public var position: SignaturePosition

    /// No signature.
    public static let none: DraftSignature = DraftSignature(text: "", position: .afterText)

    /// Create a signature to write.
    ///
    /// - Parameters:
    ///   - text: The signature in Markdown; empty for none.
    ///   - position: Where it goes in a reply or forward.
    public init(text: String, position: SignaturePosition) {
        self.text = text
        self.position = position
    }
}

extension AccountInfo {
    /// The account's choices for its signature, as one value.
    public var signatureChoices: SignatureChoices {
        SignatureChoices(
            onNew: signatureOnNew, onReplies: signatureOnReplies, onForwards: signatureOnForwards,
            position: signatureAtEnd ? .atEnd : .afterText)
    }

    /// Whether the account has a signature at all (one that is not blank).
    /// A message written from such an account has the "Add signature"
    /// checkbox, whatever the account's switches say.
    public var hasSignature: Bool {
        !signature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether a kind of mail from this account is sent with its signature
    /// unless the message itself says otherwise: the account has one and the
    /// kind's switch is on. It is what a new message's "Add signature"
    /// checkbox starts with.
    ///
    /// - Parameter kind: The kind of mail.
    /// - Returns: `true` when the signature is added.
    public func signs(_ kind: DraftKind) -> Bool {
        guard hasSignature else {
            return false
        }
        switch kind {
        case .new:
            return signatureOnNew
        case .reply:
            return signatureOnReplies
        case .forward:
            return signatureOnForwards
        }
    }

    /// What the editor writes into a draft of a kind for this account's
    /// signature when the message follows the account's switches: see
    /// `draftSignature(for:adds:)` with `signs(kind)`.
    ///
    /// - Parameter kind: The kind of mail.
    /// - Returns: The signature to write and where.
    public func draftSignature(for kind: DraftKind) -> DraftSignature {
        draftSignature(for: kind, adds: signs(kind))
    }

    /// What the editor writes into a draft of a kind for this account's
    /// signature, given the message's own choice ("Add signature"). Nothing
    /// when the message is not signed or the account has no signature, and
    /// nothing for a forward signed at the very end: the forwarded original
    /// is not part of the draft's text, so the core adds that signature
    /// after the original when the message is sent. A reply that carries
    /// its original apart from its text is asked for as a forward
    /// (`DraftKind.layout(originalApart:)`).
    ///
    /// - Parameters:
    ///   - kind: The kind of mail the draft's text is laid out as.
    ///   - adds: Whether this message gets the signature.
    /// - Returns: The signature to write and where.
    public func draftSignature(for kind: DraftKind, adds: Bool) -> DraftSignature {
        let position: SignaturePosition = signatureAtEnd ? .atEnd : .afterText
        guard adds, hasSignature else {
            return DraftSignature(text: "", position: position)
        }
        switch (kind, position) {
        case (.forward, .atEnd):
            return DraftSignature(text: "", position: position)
        case (.forward, .afterText), (.new, .afterText), (.new, .atEnd), (.reply, .afterText), (.reply, .atEnd):
            return DraftSignature(text: signature, position: position)
        }
    }
}

extension ComposeDraft {
    /// The kind of mail this draft is: a reply answers a message, a forward
    /// names the message it forwards or carries a quoted original.
    public var kind: DraftKind {
        if inReplyTo != nil {
            return .reply
        }
        return forwardOf != nil || quoted != nil ? .forward : .new
    }

    /// The kind this draft's text is laid out as, for writing the signature
    /// into it: a reply or forward is laid out as a forward while it
    /// carries its original apart from the text, else as a reply (`DraftKind.layout(originalApart:)`).
    public var textKind: DraftKind {
        kind.layout(originalApart: quoted != nil)
    }

    /// The text a reply or forward starts with: the core's text with the
    /// signature in its place.
    ///
    /// - Parameters:
    ///   - text: The core's text: empty lines to type in, then the original (a
    ///     reply's quote; nothing for a forward, whose original travels apart).
    ///   - signature: The signature to write and where.
    /// - Returns: The text with the signature block right after the typing
    ///   space, or at the very end.
    public static func placing(_ signature: DraftSignature, in text: String) -> String {
        let block: String = signatureBlock(signature.text)
        switch signature.position {
        case .afterText:
            return withSignature(block, above: text)
        case .atEnd:
            return withSignature(block, below: text)
        }
    }

    /// Put a signature block after the original text of a reply.
    ///
    /// - Parameters:
    ///   - block: The block from `signatureBlock(_:)`; empty for no signature.
    ///   - text: The core's text: empty lines, then the original.
    /// - Returns: The text with the block after the original; a text with no
    ///   original (a forward) is the block alone, as `withSignature(_:above:)` gives.
    public static func withSignature(_ block: String, below text: String) -> String {
        guard !block.isEmpty else {
            return text
        }
        let original: Substring = text.drop(while: { $0.isNewline })
        guard !original.isEmpty else {
            return block
        }
        var kept: Substring = text[...]
        while let last = kept.last, last.isNewline {
            kept = kept.dropLast()
        }
        return kept + block
    }

    /// A draft's text after its sending account changed: the old account's
    /// signature, where it still stands as written, gives way to the new
    /// account's in the new account's place. A signature the user edited is
    /// left alone, and so is the whole text then.
    ///
    /// - Parameters:
    ///   - markdown: The draft's text.
    ///   - kind: The kind of mail.
    ///   - old: What the old account wrote.
    ///   - new: What the new account writes.
    /// - Returns: The text to continue with.
    public static func swappingSignature(
        in markdown: String, kind: DraftKind, from old: DraftSignature, to new: DraftSignature
    ) -> String {
        let oldBlock: String = signatureBlock(old.text)
        let newBlock: String = signatureBlock(new.text)
        // The text without the old signature: the typing space and the original.
        let bare: String
        if oldBlock.isEmpty {
            switch kind {
            case .new, .forward:
                bare = markdown
            case .reply:
                // Only an untouched typing space says where the user's text ends.
                guard new.position == .atEnd || markdown.hasPrefix("\n\n") else {
                    return markdown
                }
                bare = markdown
            }
        } else if markdown.hasPrefix(oldBlock + "\n\n") {
            // An untouched reply: the signature sits above the original.
            bare = "\n\n" + String(markdown.dropFirst(oldBlock.count).drop(while: { $0.isNewline }))
        } else if markdown.hasSuffix(oldBlock) {
            bare = String(markdown.dropLast(oldBlock.count))
        } else {
            return markdown
        }
        guard !newBlock.isEmpty else {
            return bare
        }
        switch kind {
        case .new, .forward:
            return bare + newBlock
        case .reply:
            switch new.position {
            case .afterText:
                return bare.hasPrefix("\n\n") ? withSignature(newBlock, above: bare) : bare + newBlock
            case .atEnd:
                return withSignature(newBlock, below: bare)
            }
        }
    }
}

/// The wording of the signature rows in Settings › Accounts (Figma
/// 356:43451): one switch per kind of mail, then the place.
public enum SignatureText {
    /// The places a signature can go, in menu order.
    public static let positions: [SignaturePosition] = [.afterText, .atEnd]

    /// The title of a message's own checkbox (the quick reply's actions row
    /// and the compose window's bottom bar, Figma "Quick reply, signature
    /// checkbox on" 570:71897 and "Compose, forward with signature checkbox
    /// in the bottom bar on, signature shown" 570:72160).
    public static let addToMessage: String = "Add signature"

    /// The label of the "In replies and forwards" row.
    public static let positionRow: String = "In replies and forwards"

    /// The label over the three checkboxes.
    public static let kindsLabel: String = "Add signature to"

    /// A kind's checkbox title, read after "Add signature to".
    ///
    /// - Parameter kind: The kind of mail.
    /// - Returns: "New mail", "Replies" or "Forwards".
    public static func title(of kind: DraftKind) -> String {
        switch kind {
        case .new:
            return "New mail"
        case .reply:
            return "Replies"
        case .forward:
            return "Forwards"
        }
    }

    /// What VoiceOver calls a kind's checkbox, which has no "Add signature
    /// to" of its own.
    ///
    /// - Parameter kind: The kind of mail.
    /// - Returns: "Add signature to new mail", "… to replies" or "… to forwards".
    public static func accessibilityLabel(of kind: DraftKind) -> String {
        "\(kindsLabel) \(title(of: kind).lowercased())"
    }

    /// A place's menu label.
    ///
    /// - Parameter position: The place.
    /// - Returns: "After my text" or "At the very end".
    public static func title(of position: SignaturePosition) -> String {
        switch position {
        case .afterText:
            return "After my text"
        case .atEnd:
            return "At the very end"
        }
    }
}

extension SignatureChoices {
    /// Whether a kind of mail gets the signature.
    ///
    /// - Parameter kind: The kind of mail.
    /// - Returns: The kind's switch.
    public func isOn(_ kind: DraftKind) -> Bool {
        switch kind {
        case .new:
            return onNew
        case .reply:
            return onReplies
        case .forward:
            return onForwards
        }
    }

    /// Turn a kind's switch on or off.
    ///
    /// - Parameters:
    ///   - isOn: The new value.
    ///   - kind: The kind of mail.
    public mutating func set(_ isOn: Bool, for kind: DraftKind) {
        switch kind {
        case .new:
            onNew = isOn
        case .reply:
            onReplies = isOn
        case .forward:
            onForwards = isOn
        }
    }

    /// Whether the place matters: replies or forwards are signed.
    public var showsPosition: Bool {
        onReplies || onForwards
    }
}
