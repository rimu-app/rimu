import Foundation

/// The names "Save All…" writes attachments under (Figma "38 · Save all
/// attachments"): each attachment's own name made safe, and, when a file
/// of that name is already in the folder, the same name with a number
/// before the extension, as Finder does it.
public enum AttachmentSaveNames {
    /// The most numbered names tried for one file before giving up.
    public static let maxNumber: Int = 9999

    /// The name an attachment is saved under when the folder has no file of
    /// that name: the message's name made a safe single path component,
    /// "Untitled" when the message gives none.
    ///
    /// - Parameter filename: The attachment's name from the message (untrusted, possibly empty).
    /// - Returns: The safe name.
    public static func base(_ filename: String) -> String {
        AttachmentSession.sanitizedName(filename.isEmpty ? "Untitled" : filename)
    }

    /// A name with a number, Finder style: the number goes after a space
    /// before the extension ("invoice 2.pdf"), at the end of a name without
    /// one ("README 2").
    ///
    /// - Parameters:
    ///   - name: The safe name.
    ///   - number: The number; 1 or less gives the name itself.
    /// - Returns: The numbered name.
    public static func numbered(_ name: String, _ number: Int) -> String {
        guard number > 1 else {
            return name
        }
        let whole: NSString = name as NSString
        let ext: String = whole.pathExtension
        let stem: String = whole.deletingPathExtension
        // ".profile"-like names and names that end in a dot have no extension to keep.
        guard !ext.isEmpty, !stem.isEmpty else {
            return "\(name) \(number)"
        }
        return "\(stem) \(number).\(ext)"
    }
}

/// What "Save All…" did: the files written, and the attachments that could
/// not be written with the reason for each.
public struct SaveAllResult: Equatable, Sendable {
    /// One attachment that could not be saved.
    public struct Failure: Equatable, Sendable {
        /// The attachment's name as the chips show it.
        public let name: String
        /// Why, in a few words.
        public let reason: String

        /// Create a failure.
        ///
        /// - Parameters:
        ///   - name: The attachment's name.
        ///   - reason: Why it was not saved.
        public init(name: String, reason: String) {
            self.name = name
            self.reason = reason
        }
    }

    /// The files written, in the attachments' order.
    public let saved: [URL]
    /// The attachments that were not written, in order.
    public let failures: [Failure]

    /// Create a result.
    ///
    /// - Parameters:
    ///   - saved: The files written.
    ///   - failures: The attachments not written.
    public init(saved: [URL], failures: [Failure]) {
        self.saved = saved
        self.failures = failures
    }

    /// How many attachments were to be saved.
    public var total: Int {
        saved.count + failures.count
    }
}

/// The wording of "Save All…".
public enum SaveAllText {
    /// The link after the chips and the last line of a chip's menu.
    public static let link: String = "Save All…"
    /// What VoiceOver reads for the link.
    public static let linkLabel: String = "Save all attachments"
    /// The toast's action.
    public static let showInFinder: String = "Show in Finder"
    /// Why the File menu's command is unavailable for a message with one attachment or none.
    public static let tooFew: String = "The message has fewer than two attachments"

    /// The toast after every file was saved.
    ///
    /// - Parameters:
    ///   - count: How many files.
    ///   - folder: The folder's name as Finder shows it.
    /// - Returns: "Saved 2 files to Downloads".
    public static func saved(count: Int, folder: String) -> String {
        "Saved \(count) \(count == 1 ? "file" : "files") to \(folder)"
    }

    /// The notice when something could not be saved; `nil` when everything was.
    ///
    /// - Parameter result: What was saved and what was not.
    /// - Returns: "Saved 1 of 2 files. Could not save a.csv: …", with "and
    ///   2 more" after the name when several failed, or "Could not save
    ///   the attachments: …" when nothing was saved.
    public static func failure(_ result: SaveAllResult) -> String? {
        guard let first = result.failures.first else {
            return nil
        }
        if result.saved.isEmpty {
            return "Could not save the attachments: \(first.reason)"
        }
        let more: Int = result.failures.count - 1
        let names: String = more > 0 ? "\(first.name) and \(more) more" : first.name
        return "Saved \(result.saved.count) of \(result.total) files. Could not save \(names): \(first.reason)"
    }
}

extension AttachmentSession {
    /// Save bytes into a folder under a name that replaces nothing: the
    /// name itself when it is free, else the first free numbered name
    /// ("invoice 2.pdf", "invoice 3.pdf", …). Written and marked as
    /// downloaded like every saved attachment (`saveMarked`); each name is
    /// claimed with a move that refuses a taken name, so a file that
    /// appears meanwhile is not replaced either.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - name: The safe name wanted (`AttachmentSaveNames.base`).
    ///   - folder: The folder.
    /// - Returns: The file written.
    /// - Throws: File system errors, the quarantine's error, or
    ///   `CocoaError(.fileWriteFileExists)` when no numbered name was free.
    public func saveNumbered(_ data: Data, name: String, in folder: URL) throws -> URL {
        try saveMarked(data, in: folder) { file in
            for number in 1...AttachmentSaveNames.maxNumber {
                let destination: URL = folder.appendingPathComponent(
                    AttachmentSaveNames.numbered(name, number), isDirectory: false)
                do {
                    try AttachmentSession.install(file, at: destination)
                    return destination
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                }
            }
            throw CocoaError(.fileWriteFileExists)
        }
    }
}
