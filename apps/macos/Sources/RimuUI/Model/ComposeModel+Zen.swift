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

    /// The recipients for the Zen footer, which shows no address field: "To
    /// Anna Petrova", "To Anna Petrova +2" or "No recipients". The first one
    /// stands with the name of their field, To before Cc before Bcc; the
    /// number counts all the others, whichever field they are in.
    var zenRecipients: String {
        let recipients: [(field: AddressField, label: String)] = AddressField.allCases.flatMap { field in
            zenRecipients(in: field).map { (field, $0.label) }
        }
        guard let first = recipients.first else {
            return "No recipients"
        }
        let name: String = "\(first.field.label) \(first.label)"
        return recipients.count > 1 ? "\(name) +\(recipients.count - 1)" : name
    }

    /// Everybody the message goes to as they were entered, a line for each
    /// field that has someone: the footer's tooltip and what VoiceOver reads there.
    var zenRecipientList: String {
        let lines: [String] = AddressField.allCases.compactMap { field in
            let entries: [String] = zenRecipients(in: field).map(\.entry)
            return entries.isEmpty ? nil : "\(field.label) \(entries.joined(separator: ", "))"
        }
        return lines.isEmpty ? zenRecipients : lines.joined(separator: "\n")
    }

    /// A field's recipients. A valid address still being typed counts.
    ///
    /// - Parameter field: The field.
    /// - Returns: Each one as entered and as their chip names them, in order.
    private func zenRecipients(in field: AddressField) -> [(entry: String, label: String)] {
        let typed: String = typing(in: field).trimmingCharacters(in: .whitespaces)
        let last: [(entry: String, label: String)] =
            AddressList.address(in: typed).map { [(typed, knownName(of: $0) ?? $0)] } ?? []
        return chips(in: field).map { ($0.entry, $0.label) } + last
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
