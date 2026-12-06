import Darwin
import Foundation

/// Marks files as downloaded from the internet (quarantined), so Gatekeeper
/// checks them before anything can run them.
public protocol FileQuarantine: Sendable {
    /// Set the quarantine mark on a file.
    ///
    /// - Parameter file: The file.
    /// - Throws: The file system's error when the mark cannot be set.
    func mark(_ file: URL) throws

    /// Whether a file carries the quarantine mark.
    ///
    /// - Parameter file: The file.
    /// - Returns: `true` when the mark is on the file.
    func isMarked(_ file: URL) -> Bool
}

/// The system's quarantine: the `com.apple.quarantine` attribute, set
/// through the file's quarantine resource value.
public struct SystemQuarantine: FileQuarantine {
    /// Create the system quarantine.
    public init() {}

    /// Mark a file as downloaded by Rimu.
    ///
    /// - Parameter file: The file.
    /// - Throws: The error from setting the resource value.
    public func mark(_ file: URL) throws {
        var url: URL = file
        var values: URLResourceValues = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineAgentName": "Rimu",
            "LSQuarantineType": "LSQuarantineTypeOtherDownload",
        ]
        try url.setResourceValues(values)
    }

    /// Whether the `com.apple.quarantine` attribute is on the file itself
    /// (read from disk, not from a cached resource value).
    ///
    /// - Parameter file: The file.
    /// - Returns: `true` when the attribute is present and not empty.
    public func isMarked(_ file: URL) -> Bool {
        getxattr(file.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0
    }
}

/// Why a file was not handed on.
public enum QuarantineError: Error, LocalizedError, Equatable {
    /// The quarantine mark was set but did not take.
    case notMarked

    /// The message shown.
    public var errorDescription: String? {
        switch self {
        case .notMarked:
            return "the file could not be marked as downloaded"
        }
    }
}

/// Writes attachments to a private per-session temporary directory for Quick
/// Look and Open, and removes that directory on quit.
///
/// Every file lands in its own random subdirectory with a sanitised name, so a
/// hostile name (`../../x`, an absolute path, slashes, NULs) can never leave
/// the session directory. Files are written owner-only without the execute
/// bit and marked as downloaded (quarantined), so Gatekeeper checks them if
/// anything tries to launch them; a file whose mark fails is removed.
public final class AttachmentSession: @unchecked Sendable {
    /// The app's session, removed by the app delegate on quit.
    public static let shared: AttachmentSession = AttachmentSession(
        base: FileManager.default.temporaryDirectory
    )

    /// The longest file name written, in UTF-8 bytes (file systems allow 255).
    public static let maxNameBytes: Int = 200

    /// The session directory.
    public let directory: URL
    /// Marks written files as downloaded.
    public let quarantine: any FileQuarantine
    /// Guards directory creation.
    private let lock: NSLock = NSLock()

    /// Create a session under a base directory (tests pass their own).
    ///
    /// - Parameters:
    ///   - base: Where the session directory is created.
    ///   - quarantine: Marks written files; defaults to the system's.
    public init(base: URL, quarantine: any FileQuarantine = SystemQuarantine()) {
        directory = base.appendingPathComponent("rimu-attachments-\(UUID().uuidString)", isDirectory: true)
        self.quarantine = quarantine
    }

    /// Write an attachment, mark it as downloaded and check that the mark
    /// took, and return its file URL. When anything fails nothing is left.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - filename: The name from the message (untrusted).
    /// - Returns: The written file, inside `directory`.
    /// - Throws: File system errors, `CocoaError(.fileWriteInvalidFileName)`
    ///   if the path would leave the session directory, or
    ///   `QuarantineError.notMarked` when the mark did not take.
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
        do {
            try data.write(to: file, options: [.withoutOverwriting])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            try mark(file, verify: true)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return file
    }

    /// Mark a file as downloaded with this session's quarantine.
    ///
    /// - Parameters:
    ///   - file: The file.
    ///   - verify: Whether to read the mark back and fail when it is missing
    ///     (some volumes accept the mark without keeping it).
    /// - Throws: The quarantine's error, or `QuarantineError.notMarked`.
    public func mark(_ file: URL, verify: Bool) throws {
        try quarantine.mark(file)
        if verify, !quarantine.isMarked(file) {
            throw QuarantineError.notMarked
        }
    }

    /// Remove a file written by `write(_:filename:)`, with its folder.
    ///
    /// - Parameter file: The written file; anything outside the session is left alone.
    public func discard(_ file: URL) {
        let folder: URL = file.deletingLastPathComponent()
        guard Self.isInside(folder, directory) else {
            return
        }
        try? FileManager.default.removeItem(at: folder)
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
}
