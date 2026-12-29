import Foundation
import RimuCore

/// What is open where a command is given, for the commands that print, save,
/// copy or search it: taken with the command (`CommandTarget`), so that they are
/// about it also when something else is opened before their task begins.
struct OpenTarget {
    /// The conversation or message.
    let row: MessageRow
    /// The subject shown above it: translated, or from inside the encryption,
    /// where the pane shows that; empty when there is none.
    let subject: String
    /// Its messages, oldest first; empty while the reading pane shows something else.
    let messages: [MessageRow]
    /// The message a reply would answer, or the one whose menu the command was chosen in.
    let message: MessageRow
    /// Whether `message` is the one meant; `false` when that could not be
    /// read and the row's own stands in for it.
    let hasMessage: Bool
    /// Whether `messages` is the whole conversation, as far as is known.
    let hasConversation: Bool
    /// The translations messages are shown in, by message; none for one shown as it was written.
    let translations: [UInt64: MarkdownTranslation]
    /// How `messages` and `message` are shown, by message.
    let views: [UInt64: MarkdownView]
    /// The messages whose remote images are loaded on screen.
    let remoteAllowed: Set<UInt64>
    /// The attachments of `message`, as far as they are loaded.
    let attachments: [AttachmentInfo]
}

extension AppModel {
    /// What is open now; `nil` with nothing open, or several conversations selected.
    var openTarget: OpenTarget? {
        guard printUnavailableReason == nil, let row = actionRow else {
            return nil
        }
        let shown: ReaderModel = activeReader
        let isShown: Bool = shown.state.row?.id == row.id
        let messages: [ThreadMessage] = isShown ? shown.state.messages : []
        let wanted: UInt64? = isShown ? shown.replyTargetID : row.id
        let message: MessageRow = messages.first { $0.id == wanted }?.message ?? row
        return openTarget(row: row, messages: messages, message: message, hasMessage: message.id == wanted, in: shown)
    }

    /// What is open in a reader, with one of its messages as the one a
    /// command is about (chosen in that message's "More" menu).
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - shown: The reader showing it.
    /// - Returns: The target, or `nil` when the reader does not show the message.
    func openTarget(for messageID: UInt64, in shown: ReaderModel) -> OpenTarget? {
        guard let row = shown.state.row, let message = shown.state.messages.first(where: { $0.id == messageID }) else {
            return nil
        }
        return openTarget(row: row, messages: shown.state.messages, message: message.message, hasMessage: true, in: shown)
    }

    /// The subject a reader shows in place of its row's own: translated, or
    /// from inside the message's encryption.
    ///
    /// - Parameter shown: The reader.
    /// - Returns: The subject, or `nil` when the row's own is shown.
    func subjectInPlaceOfRow(in shown: ReaderModel) -> String? {
        translatedSubject(in: shown) ?? shown.subjectInsideEncryption
    }

    /// Put together what is open.
    ///
    /// - Parameters:
    ///   - row: The conversation or message.
    ///   - messages: Its messages as the reader has them, oldest first; none while it shows something else.
    ///   - message: The message a command for one is about.
    ///   - hasMessage: Whether that is the message meant.
    ///   - shown: The reader.
    /// - Returns: The target.
    private func openTarget(
        row: MessageRow, messages: [ThreadMessage], message: MessageRow, hasMessage: Bool, in shown: ReaderModel
    ) -> OpenTarget {
        let translations: [(UInt64, MarkdownTranslation)] = messages.compactMap { message in
            message.shownTranslation.map { (message.id, $0) }
        }
        let ids: Set<UInt64> = Set(messages.map(\.id)).union([message.id])
        let views: [(UInt64, MarkdownView)] = ids.map { ($0, shown.markdownView(of: $0)) }
        return OpenTarget(
            row: row, subject: (messages.isEmpty ? nil : subjectInPlaceOfRow(in: shown)) ?? row.subject,
            messages: messages.map(\.message), message: message, hasMessage: hasMessage,
            hasConversation: messages.isEmpty ? row.threadCount <= 1 : shown.newestMessageID != nil,
            translations: Dictionary(translations, uniquingKeysWith: { first, _ in first }),
            views: Dictionary(views, uniquingKeysWith: { first, _ in first }),
            remoteAllowed: shown.remoteAllowed,
            attachments: shown.state.messages.first { $0.id == message.id }?.details?.attachments ?? [])
    }
}

extension ThreadMessage {
    /// The translation the message is shown in now; `nil` while it is shown
    /// as it was written or is still being translated.
    var shownTranslation: MarkdownTranslation? {
        switch translation {
        case .original, .translating:
            return nil
        case .translated:
            guard let from = translatable?.language, let to = translatedInto else {
                return nil
            }
            return MarkdownTranslation(from: from, to: to, languageName: TranslationLanguage.name(of: from))
        }
    }
}
