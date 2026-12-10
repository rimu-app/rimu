import Foundation
import RimuCore

/// Translation: the note's links in a reader, and Settings › Translation.
extension AppModel {
    /// The translation note of a message, or `nil` when it has none: this
    /// build cannot translate, the message's language is unknown or is one
    /// the user reads, or it is the language mail is translated into.
    ///
    /// - Parameter message: The message.
    /// - Returns: The note.
    public func translationNote(for message: ThreadMessage) -> TranslationNote? {
        guard translation.isBuilt else {
            return nil
        }
        return TranslationNote(
            message: message, reads: { translation.settings.reads($0) },
            always: { translation.settings.alwaysTranslates($0) }, download: { translation.downloads[$0] })
    }

    /// The subject a thread header shows: the translated subject while the
    /// thread's newest translated message is shown translated, else `nil`
    /// (the row's own subject).
    ///
    /// - Parameter reader: The reader showing the thread.
    /// - Returns: The translated subject, if any.
    public func translatedSubject(in reader: ReaderModel) -> String? {
        for message in reader.state.messages.reversed() {
            if case .translated(let subject) = message.translation, !subject.isEmpty {
                return subject
            }
        }
        return nil
    }

    /// Carry out a link of a message's translation note in the reader
    /// showing it. A translation that cannot be made leaves the message as
    /// it was written and shows a notice.
    ///
    /// - Parameters:
    ///   - action: The link.
    ///   - messageID: The message.
    ///   - reader: The reader showing it (the mailbox tab's or a mail tab's).
    public func translation(_ action: TranslationAction, messageID: UInt64, in reader: ReaderModel) async {
        guard let translatable = reader.state.messages.first(where: { $0.id == messageID })?.translatable else {
            return
        }
        let language: String = translatable.language
        switch action {
        case .translate:
            await translate(messageID, in: reader)
        case .downloadAndTranslate, .tryAgain:
            guard await translation.download(language, expectedBytes: translatable.downloadBytes) else {
                return
            }
            translationNeedChanged(language: language, downloadBytes: 0)
            await translate(messageID, in: reader)
        case .alwaysTranslate:
            translation.settings.addAlwaysLanguage(language)
            let message: ThreadMessage? = reader.state.messages.first { $0.id == messageID }
            if message?.translation == .original {
                let needsDownload: Bool = (message?.translatable?.downloadBytes ?? 0) > 0
                await translation(needsDownload ? .downloadAndTranslate : .translate, messageID: messageID, in: reader)
            }
        case .neverTranslate:
            translation.settings.addReadLanguage(language)
        case .cancelDownload:
            translation.cancelDownload()
        case .showOriginal:
            await reader.showOriginal(messageID)
        }
    }

    /// Show a message translated; a failure shows as a notice.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - reader: The reader showing it.
    private func translate(_ messageID: UInt64, in reader: ReaderModel) async {
        do {
            try await reader.translate(messageID)
        } catch {
            notice = "Could not translate: \(ErrorText.describe(error))"
        }
    }

    /// Tell every open reader that a language's models were downloaded or removed.
    ///
    /// - Parameters:
    ///   - language: The language.
    ///   - downloadBytes: What translating it needs now.
    private func translationNeedChanged(language: String, downloadBytes: UInt64) {
        reader.translationNeedChanged(language: language, downloadBytes: downloadBytes)
        for tab in conversationTabs {
            tab.reader.translationNeedChanged(language: language, downloadBytes: downloadBytes)
        }
    }

    /// Remove a downloaded language (Settings › Translation, its row's
    /// "Remove"); open messages in that language offer the download again.
    /// A failure shows as a notice.
    ///
    /// - Parameter language: The language.
    public func removeDownloadedLanguage(_ language: DownloadedLanguage) async {
        if await !translation.remove(language) {
            notice = "Could not remove \(TranslationLanguage.name(of: language.code))"
        }
        guard let target = translation.target else {
            return
        }
        let service: MailService = self.service
        let code: String = language.code
        let bytes: UInt64? = await Background.value {
            try? service.translationNeed(from: code, to: target).downloadBytes
        }
        if let bytes {
            translationNeedChanged(language: code, downloadBytes: bytes)
        }
    }
}
