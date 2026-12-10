import Foundation

/// A link of the translation note.
public enum TranslationAction: Hashable, Sendable {
    /// "Translate": show the message translated.
    case translate
    /// "Download and translate · 31 MB": fetch the language's models, then translate.
    case downloadAndTranslate
    /// "Never translate Russian": add the language to the ones the user reads.
    case neverTranslate
    /// "Cancel": stop the download.
    case cancelDownload
    /// "Show original": show the message as it was written.
    case showOriginal
    /// "Try again": start the failed download again.
    case tryAgain
}

/// What the translation note of a message shows.
public enum TranslationNoteState: Equatable, Sendable {
    /// The message can be translated now.
    case offered
    /// The language's models must be downloaded first.
    case downloadNeeded(bytes: UInt64)
    /// The models are downloading.
    case downloading(doneBytes: UInt64, totalBytes: UInt64)
    /// The message is being translated.
    case translating
    /// The message is shown translated.
    case translated
    /// The download failed.
    case failed
}

/// A download of a language's models, as the notes of that language show it.
public enum TranslationDownloadState: Equatable, Sendable {
    /// Running, with the bytes fetched and the bytes in all.
    case running(doneBytes: UInt64, totalBytes: UInt64)
    /// It failed.
    case failed
}

/// One link of the note: its label and what it does.
public struct TranslationLink: Hashable, Sendable {
    /// The label.
    public let title: String
    /// What it does.
    public let action: TranslationAction
}

/// The Figma "Translation note" of a message in a language the user does
/// not read: a globe, a summary and links, by state.
public struct TranslationNote: Equatable, Sendable {
    /// The message's language, as the core's code.
    public let language: String
    /// What the note shows.
    public let state: TranslationNoteState

    /// The note of a message, or `nil` when it has none.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - reads: Whether the user reads a language (such mail has no note).
    ///   - download: The state of a download of a language's models, if one
    ///     runs or failed.
    public init?(
        message: ThreadMessage, reads: (String) -> Bool, download: (String) -> TranslationDownloadState?
    ) {
        guard let translatable = message.translatable else {
            return nil
        }
        self.language = translatable.language
        switch message.translation {
        case .translated:
            self.state = .translated
            return
        case .translating:
            self.state = .translating
            return
        case .original:
            break
        }
        guard !reads(translatable.language) else {
            return nil
        }
        switch download(translatable.language) {
        case .running(let done, let total):
            self.state = .downloading(doneBytes: done, totalBytes: total)
        case .failed:
            self.state = .failed
        case nil:
            self.state = translatable.downloadBytes > 0 ? .downloadNeeded(bytes: translatable.downloadBytes) : .offered
        }
    }

    /// Create a note in a given state (previews and tests).
    ///
    /// - Parameters:
    ///   - language: The message's language.
    ///   - state: What the note shows.
    public init(language: String, state: TranslationNoteState) {
        self.language = language
        self.state = state
    }

    /// The language's name ("Russian").
    public var languageName: String {
        TranslationLanguage.name(of: language)
    }

    /// The text after the globe.
    public var summary: String {
        switch state {
        case .offered, .downloadNeeded:
            return languageName
        case .downloading(let done, let total):
            return "Downloading \(languageName) · \(Self.megabytes(done)) of \(Self.megabytes(total)) MB"
        case .translating:
            return "Translating"
        case .translated:
            return "Translated from \(languageName)"
        case .failed:
            return "Couldn't download \(languageName)"
        }
    }

    /// The links at the right, in order.
    public var links: [TranslationLink] {
        let never: TranslationLink = TranslationLink(title: "Never translate \(languageName)", action: .neverTranslate)
        switch state {
        case .offered:
            return [TranslationLink(title: "Translate", action: .translate), never]
        case .downloadNeeded(let bytes):
            let title: String = "Download and translate · \(Self.megabytes(bytes)) MB"
            return [TranslationLink(title: title, action: .downloadAndTranslate), never]
        case .downloading:
            return [TranslationLink(title: "Cancel", action: .cancelDownload)]
        case .translating:
            return []
        case .translated:
            return [TranslationLink(title: "Show original", action: .showOriginal)]
        case .failed:
            return [TranslationLink(title: "Try again", action: .tryAgain)]
        }
    }

    /// A size in whole megabytes, at least 1 for anything above nothing.
    ///
    /// - Parameter bytes: The size.
    /// - Returns: The megabytes, rounded.
    public static func megabytes(_ bytes: UInt64) -> UInt64 {
        bytes == 0 ? 0 : max(1, (bytes + 500_000) / 1_000_000)
    }
}
