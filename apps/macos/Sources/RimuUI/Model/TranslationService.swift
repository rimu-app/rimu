import Foundation
import RimuCore

/// The core's translation calls: what language a message is in, the model
/// downloads and a message rendered in another language. Mail is translated
/// on this Mac; only the model downloads use the network.
public protocol TranslationService: AnyObject, Sendable {
    /// Whether this build can translate. Answers from memory.
    ///
    /// - Returns: `false` for a core built without the translation engine.
    func translationBuilt() -> Bool

    /// The languages mail can be translated into. Answers from memory.
    ///
    /// - Returns: The core's language codes (`en`, `de`, `zh_hant`), sorted.
    func translationTargets() -> [String]

    /// The language a message is written in, judged on this Mac.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: The language code, or `nil` when there is too little text
    ///   to be sure or the language cannot be translated.
    /// - Throws: `RimuError.NotFound` when the message is gone.
    func messageLanguage(messageId: UInt64) throws -> String?

    /// What translating between two languages still needs.
    ///
    /// - Parameters:
    ///   - from: The language to translate from.
    ///   - to: The language to translate into.
    /// - Returns: The models to download and their size; nothing and zero
    ///   when the pair is ready.
    /// - Throws: `RimuError.Invalid` when the pair cannot be translated.
    func translationNeed(from: String, to: String) throws -> TranslationNeed

    /// Download the models that translate one language into another.
    /// Blocks until the download ends: call it off the main thread. It
    /// continues from where an earlier download stopped, and sends nothing
    /// about the user or their mail.
    ///
    /// - Parameters:
    ///   - from: The language to translate from.
    ///   - to: The language to translate into.
    ///   - progress: Called on the downloading thread with the bytes
    ///     fetched and the bytes in all, about every 256 KB.
    /// - Returns: `.ready` when the models are on this Mac (at once when
    ///   they already were), `.stopped` after `stopTranslationDownload()`.
    /// - Throws: `RimuError.Network` when the download failed,
    ///   `RimuError.Storage` when the disk did, `RimuError.Invalid` when a
    ///   download is already running or the pair cannot be translated.
    func downloadTranslationModels(
        from: String, to: String, progress: @escaping @Sendable (UInt64, UInt64) -> Void
    ) throws -> TranslationDownload

    /// Ask a running translation model download to stop; what it fetched is kept.
    func stopTranslationDownload()

    /// The downloaded translation models.
    ///
    /// - Returns: Each model's two languages and its size on disk.
    func translationModels() -> [InstalledTranslationModel]

    /// Remove a downloaded translation model.
    ///
    /// - Parameters:
    ///   - from: Its source language.
    ///   - to: Its target language.
    /// - Throws: `RimuError.Storage` when the files could not be removed.
    func removeTranslationModel(from: String, to: String) throws

    /// Render a message with its text translated, on this Mac. Blocks while
    /// translating: call it off the main thread.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - allowRemote: Whether remote content loads for this rendering.
    ///   - terms: The words of a search to mark; empty marks nothing.
    ///   - from: The language the message is in.
    ///   - to: The language to show it in.
    ///   - layout: As sent or simplified (see `renderMessageLaidOut`).
    /// - Returns: The document, as `renderMessageLaidOut` returns it
    ///   with the body's text translated, and the translated subject.
    /// - Throws: `RimuError.NotFound` when a model the pair needs is not
    ///   downloaded or the message is gone, `RimuError.Invalid` when the
    ///   pair cannot be translated, `RimuError.Storage` when the engine failed.
    func renderMessageTranslated(
        messageId: UInt64, allowRemote: Bool, terms: [String], from: String, to: String, layout: MessageLayout
    ) throws -> TranslatedBody
}
