import Foundation
import RimuCore

/// A message's own choice about the signature: the "Add signature" checkbox
/// of the compose window's bottom bar and the quick reply's actions row
/// (Figma "Quick reply, signature checkbox on" 570:71897 and "Compose,
/// forward with signature checkbox in the bottom bar on, signature shown"
/// 570:72160). It starts with the sending account's switch for the kind of
/// mail, is saved and sent with the draft, and starts over when the sending
/// account changes.
extension ComposeModel {
    /// A draft with its signature choice made: one that carries none (a new
    /// message, or a draft saved before the choice existed) gets its sending
    /// account's switch for its kind of mail.
    ///
    /// - Parameters:
    ///   - draft: The draft.
    ///   - accounts: The accounts that can send.
    /// - Returns: The draft with `addsSignature` set.
    static func choosingSignature(_ draft: ComposeDraft, accounts: [AccountInfo]) -> ComposeDraft {
        guard draft.addsSignature == nil else {
            return draft
        }
        var draft: ComposeDraft = draft
        draft.addsSignature = accounts.first { $0.id == draft.accountID }?.signs(draft.kind) ?? false
        return draft
    }

    /// Whether this message is sent with the sending account's signature.
    public var addsSignature: Bool {
        draft.addsSignature ?? account?.signs(draft.kind) ?? false
    }

    /// Whether the "Add signature" checkbox shows: the sending account has a
    /// signature, even when it does not sign this kind of mail by itself.
    public var showsSignatureCheckbox: Bool {
        account?.hasSignature ?? false
    }

    /// What the editor writes into this draft for the signature, as the
    /// checkbox stands.
    var writtenSignature: DraftSignature {
        account?.draftSignature(for: draft.textKind, adds: addsSignature) ?? .none
    }

    /// Tick or untick "Add signature" in a compose window. Where the
    /// signature is part of the text (new mail, replies that quote in their
    /// text, replies and forwards signed after the text) its block is
    /// written into the text or taken out of it, in place; a signature
    /// edited by hand is left alone. A forward, or a reply that carries its
    /// original apart from the text, signed at the very end keeps it out of
    /// the text: the core adds it after the original when the message is
    /// sent, and the window shows it there (`signatureAfterOriginal`).
    ///
    /// - Parameter adds: Whether the message gets the signature.
    public func setAddsSignature(_ adds: Bool) {
        guard adds != addsSignature, let account else {
            return
        }
        let kind: DraftKind = draft.textKind
        var updated: ComposeDraft = draft
        if adds {
            updated.markdown = ComposeDraft.addingSignature(
                account.draftSignature(for: kind, adds: true), to: draft.markdown, kind: kind)
        } else {
            updated.markdown = ComposeDraft.removingSignature(
                account.draftSignature(for: kind, adds: true), from: draft.markdown)
        }
        updated.addsSignature = adds
        draft = updated
    }

    /// The signature the core will add after the quoted original when
    /// the message is sent, for the compose window to show there: the draft
    /// carries a quoted original, "Add signature" is ticked, the account
    /// places its signature at the very end, and the text does not already
    /// hold it (the core does not sign twice). `nil` otherwise.
    public var signatureAfterOriginal: String? {
        guard draft.quoted != nil, addsSignature, let account, account.hasSignature, account.signatureAtEnd else {
            return nil
        }
        let signature: String = account.signature.trimmingCharacters(in: .whitespacesAndNewlines)
        let written: String = "-- \n" + signature
        return draft.markdown.replacingOccurrences(of: "\r\n", with: "\n").contains(written) ? nil : signature
    }
}
