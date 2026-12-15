import Foundation
import RimuCore

/// "Save All…" (Figma "38 · Save all attachments"): every attachment of
/// one message written into a folder the person picks, nothing replaced.
extension AppModel {
    /// The preference that keeps the folder used last (its path).
    public static let saveAllFolderKey: String = "attachments.saveAllFolder"

    /// Whether a message's attachments get "Save All…": two or more.
    ///
    /// - Parameter count: How many attachments the message has.
    /// - Returns: `true` from two up.
    public static func offersSaveAll(count: Int) -> Bool {
        count >= 2
    }

    /// The folder the picker opens in: the folder used last while it is
    /// still a folder, else Downloads.
    public var saveAllStartFolder: URL {
        if let path = environment.preferences.object(forKey: Self.saveAllFolderKey) as? String, !path.isEmpty {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// The attachments of the message the File menu's command takes (the
    /// one a reply would answer, as Print… and Save Message… take it), as
    /// far as the open conversation has them loaded; `nil` when the
    /// command cannot run at all.
    var openMessageAttachments: (id: UInt64, attachments: [AttachmentInfo])? {
        guard let message = openSourceMessage else {
            return nil
        }
        let shown: ReaderModel = activeReader
        let attachments: [AttachmentInfo] =
            shown.state.messages.first { $0.id == message.id }?.details?.attachments ?? []
        return (message.id, attachments)
    }

    /// Why "Save All Attachments…" cannot run now: Print's reasons, or a
    /// message with fewer than two attachments.
    var saveAllUnavailableReason: String? {
        if let reason = printUnavailableReason {
            return reason
        }
        return Self.offersSaveAll(count: openMessageAttachments?.attachments.count ?? 0) ? nil : SaveAllText.tooFew
    }

    /// The File menu's and the palette's "Save All Attachments…": save the
    /// attachments of the message a reply would answer.
    public func saveAllAttachmentsOpen() async {
        guard saveAllUnavailableReason == nil, let target = openMessageAttachments else {
            return
        }
        await saveAllAttachments(from: .message(target.id), attachments: target.attachments)
    }

    /// Ask for a folder, then save every attachment of a message into it.
    /// Cancelling the picker saves nothing. The folder is remembered for
    /// the next time, across launches.
    ///
    /// - Parameters:
    ///   - source: Where the attachments come from (a message, a file's message, the Outbox).
    ///   - attachments: The message's attachments, in order (inline pictures are not among them).
    public func saveAllAttachments(from source: AttachmentSource, attachments: [AttachmentInfo]) async {
        guard Self.offersSaveAll(count: attachments.count) else {
            return
        }
        guard let folder = await environment.folderPanel.folder(startingIn: saveAllStartFolder) else {
            return
        }
        environment.preferences.set(folder.standardizedFileURL.path, forKey: Self.saveAllFolderKey)
        await saveAllAttachments(from: source, attachments: attachments, to: folder)
    }

    /// Save every attachment of a message into a folder, each under its own
    /// name, numbered when the name is taken, and marked as downloaded.
    /// Afterwards the toast "Saved 2 files to Downloads" with "Show in
    /// Finder", or a notice naming what could not be saved.
    ///
    /// - Parameters:
    ///   - source: Where the attachments come from.
    ///   - attachments: The message's attachments, in order.
    ///   - folder: The folder to write into.
    /// - Returns: What was saved and what was not.
    @discardableResult
    public func saveAllAttachments(
        from source: AttachmentSource, attachments: [AttachmentInfo], to folder: URL
    ) async -> SaveAllResult {
        let session: AttachmentSession = attachmentSession
        var saved: [URL] = []
        var failures: [SaveAllResult.Failure] = []
        for (index, attachment) in attachments.enumerated() {
            do {
                let file: AttachmentFile = try await fetchAttachment(from: source, index: index)
                let data: Data = file.data
                let name: String = AttachmentSaveNames.base(file.filename)
                saved.append(try await Background.run { try session.saveNumbered(data, name: name, in: folder) })
            } catch {
                failures.append(
                    SaveAllResult.Failure(
                        name: attachment.filename.isEmpty ? "Untitled" : attachment.filename,
                        reason: ErrorText.describe(error)))
            }
        }
        let result: SaveAllResult = SaveAllResult(saved: saved, failures: failures)
        if let failure = SaveAllText.failure(result) {
            notice = failure
        } else {
            let name: String = FileManager.default.displayName(atPath: folder.path)
            undo.announce(UndoOffer(kind: .savedFiles(saved), label: SaveAllText.saved(count: saved.count, folder: name)))
        }
        return result
    }

    /// The toast's "Show in Finder": show the saved files selected in
    /// Finder and close the toast.
    ///
    /// - Parameter files: The files.
    public func showSavedFiles(_ files: [URL]) {
        environment.revealFiles(files)
        undo.dismiss()
    }
}
