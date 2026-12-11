import Foundation
import RimuCore

/// The translation calls, forwarded to the core.
extension RimuMailService {
    /// Forwards to `Rimu.translationBuilt()`.
    ///
    /// - Returns: Whether this build can translate.
    public func translationBuilt() -> Bool {
        core.translationBuilt()
    }

    /// Forwards to `Rimu.translationTargets()`.
    ///
    /// - Returns: The languages mail can be translated into.
    public func translationTargets() -> [String] {
        core.translationTargets()
    }

    /// Forwards to `Rimu.messageLanguage(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: Its language, if the core is sure of it.
    /// - Throws: `RimuError` when the message is gone.
    public func messageLanguage(messageId: UInt64) throws -> String? {
        try core.messageLanguage(messageId: messageId)
    }

    /// Forwards to `Rimu.translationNeed(from:to:)`.
    ///
    /// - Parameters:
    ///   - from: The language to translate from.
    ///   - to: The language to translate into.
    /// - Returns: The models to download and their size.
    /// - Throws: `RimuError.Invalid` when the pair cannot be translated.
    public func translationNeed(from: String, to: String) throws -> TranslationNeed {
        try core.translationNeed(from: from, to: to)
    }

    /// Forwards to `Rimu.downloadTranslationModels(from:to:listener:)`.
    ///
    /// - Parameters:
    ///   - from: The language to translate from.
    ///   - to: The language to translate into.
    ///   - progress: Called with the bytes fetched and the bytes in all.
    /// - Returns: How the download ended.
    /// - Throws: `RimuError` when it failed or one is already running.
    public func downloadTranslationModels(
        from: String, to: String, progress: @escaping @Sendable (UInt64, UInt64) -> Void
    ) throws -> TranslationDownload {
        try core.downloadTranslationModels(from: from, to: to, listener: TranslationProgressListener(progress: progress))
    }

    /// Forwards to `Rimu.stopTranslationDownload()`.
    public func stopTranslationDownload() {
        core.stopTranslationDownload()
    }

    /// Forwards to `Rimu.translationModels()`.
    ///
    /// - Returns: The downloaded models.
    public func translationModels() -> [InstalledTranslationModel] {
        core.translationModels()
    }

    /// Forwards to `Rimu.removeTranslationModel(from:to:)`.
    ///
    /// - Parameters:
    ///   - from: The model's source language.
    ///   - to: The model's target language.
    /// - Throws: `RimuError` when the files could not be removed.
    public func removeTranslationModel(from: String, to: String) throws {
        try core.removeTranslationModel(from: from, to: to)
    }

    /// Forwards to `Rimu.renderMessageTranslated(messageId:allowRemote:terms:from:to:layout:)`.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - allowRemote: Whether remote content loads for this rendering.
    ///   - terms: The words of a search to mark.
    ///   - from: The language the message is in.
    ///   - to: The language to show it in.
    ///   - layout: As sent or simplified.
    /// - Returns: The translated document and subject.
    /// - Throws: `RimuError` when the translation could not be made.
    public func renderMessageTranslated(
        messageId: UInt64, allowRemote: Bool, terms: [String], from: String, to: String, layout: MessageLayout
    ) throws -> TranslatedBody {
        try core.renderMessageTranslated(
            messageId: messageId, allowRemote: allowRemote, terms: terms, from: from, to: to, layout: layout)
    }
}

/// Hands the core's translation download progress to a closure.
private final class TranslationProgressListener: TranslationDownloadListener {
    /// Called with the bytes fetched and the bytes in all.
    private let progress: @Sendable (UInt64, UInt64) -> Void

    /// Create a listener.
    ///
    /// - Parameter progress: The closure to call.
    init(progress: @escaping @Sendable (UInt64, UInt64) -> Void) {
        self.progress = progress
    }

    /// See `TranslationDownloadListener.onProgress(doneBytes:totalBytes:)`.
    ///
    /// - Parameters:
    ///   - doneBytes: Bytes fetched.
    ///   - totalBytes: Bytes in all.
    func onProgress(doneBytes: UInt64, totalBytes: UInt64) {
        progress(doneBytes, totalBytes)
    }
}
