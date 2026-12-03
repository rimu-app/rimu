import Foundation

/// Writes attachments to a private per-session temporary directory for Quick
/// Look and Open, and removes that directory on quit.
///
/// Every file lands in its own random subdirectory with a sanitised name, so a
/// hostile name (`../../x`, an absolute path, slashes, NULs) can never leave
/// the session directory. Files are written owner-only without the execute
/// bit and marked as downloaded (quarantined), so Gatekeeper checks them if
/// anything tries to launch them.
public final class AttachmentSession: @unchecked Sendable {
    /// The app's session, removed by the app delegate on quit.
    public static let shared: AttachmentSession = AttachmentSession(
        base: FileManager.default.temporaryDirectory
    )

    /// The longest file name written, in UTF-8 bytes (file systems allow 255).
    public static let maxNameBytes: Int = 200

    /// The session directory.
    public let directory: URL
    /// Guards directory creation.
    private let lock: NSLock = NSLock()

    /// Create a session under a base directory (tests pass their own).
    ///
    /// - Parameter base: Where the session directory is created.
    public init(base: URL) {
        directory = base.appendingPathComponent("kitte-attachments-\(UUID().uuidString)", isDirectory: true)
    }

    /// Write an attachment and return its file URL.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - filename: The name from the message (untrusted).
    /// - Returns: The written file, inside `directory`.
    /// - Throws: File system errors, or `CocoaError(.fileWriteInvalidFileName)`
    ///   if the path would leave the session directory.
    public func write(_ data: Data, filename: String) throws -> URL {
        let folder: URL = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let file: URL = folder.appendingPathComponent(Self.sanitizedName(filename), isDirectory: false)
        guard Self.isInside(file, directory) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try data.write(to: file, options: [.withoutOverwriting])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        Self.markQuarantined(file)
        return file
    }

    /// Remove the session directory and everything in it.
    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
    }

    /// A safe single path component for an untrusted file name.
    ///
    /// Drops NULs and control characters; replaces `/`, `\\` and `:` with `_`;
    /// trims spaces and leading or trailing dots (no hidden files, no `..`);
    /// keeps at most `maxNameBytes` bytes as stored (decomposed UTF-8),
    /// preserving a short extension;
    /// falls back to "attachment".
    ///
    /// - Parameter name: The untrusted name.
    /// - Returns: The safe name.
    public static func sanitizedName(_ name: String) -> String {
        var cleaned: String = String(
            String.UnicodeScalarView(
                name.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
                    if scalar.value < 0x20 || scalar.value == 0x7F {
                        return nil
                    }
                    if scalar == "/" || scalar == "\\" || scalar == ":" {
                        return "_"
                    }
                    return scalar
                }
            )
        )
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        if cleaned.isEmpty {
            return "attachment"
        }
        guard byteLength(cleaned) > maxNameBytes else {
            return cleaned
        }
        let ext: String = (cleaned as NSString).pathExtension
        let keepExt: Bool = !ext.isEmpty && byteLength(ext) <= 16
        let suffix: String = keepExt ? "." + ext : ""
        var stem: String = keepExt ? (cleaned as NSString).deletingPathExtension : cleaned
        while byteLength(stem) + byteLength(suffix) > maxNameBytes, !stem.isEmpty {
            stem.removeLast()
        }
        let result: String = stem.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) + suffix
        return result.isEmpty || result == suffix ? "attachment" + suffix : result
    }

    /// A name's length as the file system stores it (decomposed UTF-8).
    ///
    /// - Parameter text: The name.
    /// - Returns: Its length in bytes.
    static func byteLength(_ text: String) -> Int {
        text.decomposedStringWithCanonicalMapping.utf8.count
    }

    /// Whether a file URL lies inside a directory (after resolving `..`).
    ///
    /// - Parameters:
    ///   - file: The file.
    ///   - directory: The directory.
    /// - Returns: `true` when the file is strictly inside it.
    static func isInside(_ file: URL, _ directory: URL) -> Bool {
        let filePath: String = file.standardizedFileURL.path
        let dirPath: String = directory.standardizedFileURL.path
        return filePath.hasPrefix(dirPath.hasSuffix("/") ? dirPath : dirPath + "/")
    }

    /// Mark a file as downloaded from the internet by Kitte, so Gatekeeper
    /// checks it before anything can run it.
    ///
    /// - Parameter file: The file.
    static func markQuarantined(_ file: URL) {
        var url: URL = file
        var values: URLResourceValues = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineAgentName": "Kitte",
            "LSQuarantineType": "LSQuarantineTypeOtherDownload",
        ]
        try? url.setResourceValues(values)
    }
}
