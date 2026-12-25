import AppKit
import Foundation

/// What a dragged attachment puts on the pasteboard.
///
/// It is a file promise: Finder and other apps that take promises say where
/// the file goes, and the attachment is written there under its own name only
/// when it is dropped. For apps that only read file URLs it also offers a copy
/// in the session directory, written in the background when the drag starts
/// (`stageFile()`), and handed over once it is ready.
final class AttachmentPromiseProvider: NSFilePromiseProvider, NSFilePromiseProviderDelegate, @unchecked Sendable {
    /// The attachment being dragged.
    private(set) var item: AttachmentDragItem = AttachmentDragItem(source: .message(0), index: 0, filename: "", mime: "")
    /// Writes the attachment to a URL; `false` when it failed.
    private var save: @Sendable (URL) async -> Bool = { _ in false }
    /// Writes the attachment to the session directory.
    private var stage: @Sendable () async -> URL? = { nil }
    /// Guards `staged`.
    private let lock: NSLock = NSLock()
    /// The copy in the session directory, once written.
    private var staged: URL?
    /// Where promises are written from (never the main thread).
    private let queue: OperationQueue = {
        let queue: OperationQueue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// A provider for one attachment of the main window's model.
    ///
    /// - Parameters:
    ///   - model: The main window model, which reads and writes the attachment.
    ///   - item: The attachment.
    /// - Returns: The provider, its own delegate.
    @MainActor
    static func make(model: AppModel, item: AttachmentDragItem) -> AttachmentPromiseProvider {
        let provider: AttachmentPromiseProvider = AttachmentPromiseProvider()
        provider.item = item
        provider.save = { [weak model] url in
            await model?.saveAttachment(from: item.source, index: item.index, to: url) ?? false
        }
        provider.stage = { [weak model] in
            await model?.stageAttachment(from: item.source, index: item.index)
        }
        provider.fileType = item.typeIdentifier
        provider.delegate = provider
        return provider
    }

    /// The copy in the session directory, once `stageFile()` has written it.
    var stagedFile: URL? {
        lock.withLock { staged }
    }

    /// Write the copy for apps that read file URLs. Called when a drag
    /// starts, by the view that starts it, so on the main actor.
    @MainActor
    func stageFile() async {
        let url: URL? = await stage()
        lock.withLock { staged = url }
    }

    // MARK: NSFilePromiseProviderDelegate

    /// The dropped file's name.
    ///
    /// - Parameters:
    ///   - filePromiseProvider: This provider.
    ///   - fileType: The promised type.
    /// - Returns: The attachment's name, made safe.
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        item.fileName
    }

    /// Write the attachment where the receiver asked.
    ///
    /// - Parameters:
    ///   - filePromiseProvider: This provider.
    ///   - url: The file to write.
    ///   - completionHandler: Called with `nil`, or an error when nothing was written.
    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let save: @Sendable (URL) async -> Bool = self.save
        let done: PromiseCompletion = PromiseCompletion(call: completionHandler)
        Task {
            let written: Bool = await save(url)
            done.call(written ? nil : CocoaError(.fileWriteUnknown))
        }
    }

    /// The queue the promise is written from.
    ///
    /// - Parameter filePromiseProvider: This provider.
    /// - Returns: A background queue.
    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        queue
    }

    // MARK: NSPasteboardWriting

    /// The promise types plus a file URL.
    ///
    /// - Parameter pasteboard: The drag pasteboard.
    /// - Returns: The types this drag offers.
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.fileURL]
    }

    /// The file URL is asked for only when a receiver wants it.
    ///
    /// - Parameters:
    ///   - type: A type from `writableTypes(for:)`.
    ///   - pasteboard: The drag pasteboard.
    /// - Returns: `.promised` for the file URL; the promise's own options otherwise.
    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        if type == .fileURL {
            return .promised
        }
        return super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    /// The staged copy's URL for the file URL type; the promise's own data otherwise.
    ///
    /// - Parameter type: A type from `writableTypes(for:)`.
    /// - Returns: The data, or `nil` while the copy is not ready.
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .fileURL {
            return stagedFile.flatMap { ($0 as NSURL).pasteboardPropertyList(forType: .fileURL) }
        }
        return super.pasteboardPropertyList(forType: type)
    }
}

/// Carries a promise's completion handler into a task.
private struct PromiseCompletion: @unchecked Sendable {
    /// The handler AppKit passed.
    let call: (Error?) -> Void
}
