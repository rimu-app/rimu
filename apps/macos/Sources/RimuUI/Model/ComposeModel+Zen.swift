import Foundation

/// What Zen shows of the original at the bottom of its column.
enum ZenOriginal: Equatable {
    /// The line that opens it, with the card's caption.
    case closed(caption: String)
    /// Its card.
    case open
    /// The note that an encrypted original was left out, with "Include unencrypted".
    case leftOut
}

/// Zen: what it shows besides the subject and the text.
extension ComposeModel {
    /// The message this draft forwards or answers; `nil` for a new message.
    var answeredMessage: UInt64? {
        forwardOf ?? draft.forwardOf ?? draft.inReplyTo
    }

    /// Whether the draft is a forward.
    var isForward: Bool {
        forwardOf != nil || draft.forwardOf != nil
    }

    /// Whether Zen opens with the cursor in its To line: in a forward to nobody yet.
    var zenStartsInRecipients: Bool {
        showsRecipientsInZen && isForward && recipientCount == 0
    }

    /// The original as Zen shows it; `nil` for a message without one, and
    /// until it is rendered (`renderQuoted()`).
    var zenOriginal: ZenOriginal? {
        if leavesOutEncryptedOriginal {
            return .leftOut
        }
        guard let caption = quotedCaption else {
            return nil
        }
        return isZenOriginalOpen ? .open : .closed(caption: caption)
    }

    /// The recipients for the Zen footer: "To Anna Petrova", "To Anna
    /// Petrova +2" or "No recipients". A valid address still being typed counts.
    var zenRecipients: String {
        let typed: String = typing(in: .to).trimmingCharacters(in: .whitespaces)
        let last: String? = AddressList.address(in: typed)
        let labels: [String] = chips(in: .to).map(\.label) + [last.map { knownNames[$0.lowercased()] ?? $0 }].compactMap { $0 }
        guard let first = labels.first else {
            return "No recipients"
        }
        return labels.count > 1 ? "To \(first) +\(labels.count - 1)" : "To \(first)"
    }

    /// The attachments for the Zen footer: "1 attachment", "2 attachments";
    /// `nil` when there are none. The original's own images are not counted.
    var zenAttachments: String? {
        let count: Int = draft.listedAttachments.count
        guard count > 0 else {
            return nil
        }
        return count == 1 ? "1 attachment" : "\(count) attachments"
    }
}
