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

    /// Whether the file's volume keeps extended attributes, where the mark
    /// lives. Volumes that cannot hold them (some network shares) are the
    /// only place a saved file may stay unmarked.
    ///
    /// - Parameter file: A file on the volume, which may be written to.
    /// - Returns: `false` only when the volume provably cannot hold them.
    func canHoldAttributes(_ file: URL) -> Bool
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

    /// Whether the file's volume keeps extended attributes: a test attribute
    /// is set, read back and removed, and the two calls' results are judged
    /// by `canHoldAttributes(setError:readError:)`.
    ///
    /// - Parameter file: A file on the volume (gets the test attribute briefly).
    /// - Returns: `false` only when the volume provably cannot hold attributes.
    public func canHoldAttributes(_ file: URL) -> Bool {
        let name: String = "app.rimu.probe"
        let value: [UInt8] = [1]
        guard setxattr(file.path, name, value, value.count, 0, XATTR_NOFOLLOW) == 0 else {
            return Self.canHoldAttributes(setError: errno, readError: nil)
        }
        defer { removexattr(file.path, name, XATTR_NOFOLLOW) }
        let readError: Int32? = getxattr(file.path, name, nil, 0, 0, XATTR_NOFOLLOW) < 0 ? errno : nil
        return Self.canHoldAttributes(setError: nil, readError: readError)
    }

    /// Judge the probe of `canHoldAttributes(_:)` from its two system calls.
    /// Only two results prove a volume cannot hold attributes: setting the
    /// test attribute is refused as not supported (`ENOTSUP`, `EOPNOTSUPP`),
    /// or it is accepted and then not found (`ENOATTR`). Any other error
    /// (`EACCES`, `EPERM`, `EIO`, `EROFS`, `ENOSPC`, `ERANGE`, `EINTR`, …)
    /// proves nothing, so the volume counts as able to hold them and a mark
    /// that did not take still fails the save. The `errno` domain is open,
    /// so "any other error" is a deliberate fallback, not a missed case.
    ///
    /// - Parameters:
    ///   - setError: The `errno` of a failed `setxattr`, or `nil` when it succeeded.
    ///   - readError: The `errno` of a failed `getxattr` after a successful
    ///     set, or `nil` when it read the attribute (or was not made).
    /// - Returns: `false` only for the two proofs above.
    static func canHoldAttributes(setError: Int32?, readError: Int32?) -> Bool {
        if let setError {
            return setError != ENOTSUP && setError != EOPNOTSUPP
        }
        return readError != ENOATTR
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
/// Look and Open, and removes that directory on quit (after a crash, at the
/// next launch: `TemporaryFolders`).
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
        directory = TemporaryFolders.new(.attachments, in: base)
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
            try mark(file, allowingVolumesWithoutAttributes: false)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return file
    }

    /// Mark a file as downloaded with this session's quarantine and read the
    /// mark back.
    ///
    /// - Parameters:
    ///   - file: The file.
    ///   - allowingVolumesWithoutAttributes: Whether a file on a volume that
    ///     provably cannot hold extended attributes may stay unmarked (a file
    ///     the user saves there, as browsers do); a file Rimu hands to an app
    ///     never may.
    /// - Throws: The quarantine's error, or `QuarantineError.notMarked` when
    ///   the mark did not take.
    public func mark(_ file: URL, allowingVolumesWithoutAttributes: Bool) throws {
        do {
            try quarantine.mark(file)
        } catch {
            if allowingVolumesWithoutAttributes, !quarantine.canHoldAttributes(file) {
                return
            }
            throw error
        }
        if !quarantine.isMarked(file) {
            if allowingVolumesWithoutAttributes, !quarantine.canHoldAttributes(file) {
                return
            }
            throw QuarantineError.notMarked
        }
    }

    /// Save bytes into a folder the user chose without ever leaving a broken
    /// or unmarked file there: they are written to a hidden folder inside it
    /// (same volume), readable by all and not executable, marked and checked
    /// (see `mark(_:allowingVolumesWithoutAttributes:)`), and only then moved
    /// into place by `install`. The hidden folder is always removed, so on any
    /// failure the folder is as it was.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - folder: The folder the file goes in.
    ///   - install: Moves the marked file to its final place and returns it.
    /// - Returns: What `install` returned.
    /// - Throws: File system errors, the quarantine's error,
    ///   `QuarantineError.notMarked`, or what `install` threw.
    public func saveMarked(_ data: Data, in folder: URL, install: (URL) throws -> URL) throws -> URL {
        try saveMarked(data, staging: ChosenFile.folder(in: folder), install: install)
    }

    /// Save bytes over a file the user chose (in the save panel, or by a
    /// drop), as `saveMarked(_:in:install:)` does. Works in the App Sandbox
    /// too, where only that file may be written (`ChosenFile`).
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - destination: The file to write; what is there is replaced.
    ///   - stagingFolder: Makes the folder the file is prepared in.
    /// - Returns: `destination`.
    /// - Throws: File system errors, the quarantine's error or
    ///   `QuarantineError.notMarked`; the destination is then unchanged.
    @discardableResult
    func saveMarked(
        _ data: Data, to destination: URL, stagingFolder: (URL) throws -> URL = ChosenFile.stagingFolder(for:)
    ) throws -> URL {
        try saveMarked(data, staging: stagingFolder(destination)) { file in
            try Self.install(file, replacing: destination)
        }
    }

    /// Write and mark a file in a folder made for it, install it, and remove the folder.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - staging: The folder, which is removed whatever happens.
    ///   - install: Moves the marked file to its final place and returns it.
    /// - Returns: What `install` returned.
    /// - Throws: As `saveMarked(_:in:install:)`.
    private func saveMarked(_ data: Data, staging: URL, install: (URL) throws -> URL) throws -> URL {
        defer { try? FileManager.default.removeItem(at: staging) }
        let file: URL = staging.appendingPathComponent("download", isDirectory: false)
        try data.write(to: file, options: [.withoutOverwriting])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try mark(file, allowingVolumesWithoutAttributes: true)
        return try install(file)
    }

    /// Put a marked file at a destination, replacing what is there (a choice
    /// made in the save panel, or a drop). The replacement keeps only the new
    /// file's metadata: the quarantine mark, and none of the old file's
    /// attributes, ACL or execute bits; its read and write bits are the old
    /// file's (see `replacementMode(_:)`), so an owner-only file stays
    /// owner-only.
    ///
    /// - Parameters:
    ///   - file: The marked file, on the destination's volume.
    ///   - destination: Where it goes.
    /// - Returns: `destination`.
    /// - Throws: The file system's error; the destination is then unchanged.
    public static func install(_ file: URL, replacing destination: URL) throws -> URL {
        if (try? destination.checkResourceIsReachable()) == true {
            let existing: Int = try (FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int) ?? 0o644
            try FileManager.default.setAttributes([.posixPermissions: replacementMode(existing)], ofItemAtPath: file.path)
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: file, backupItemName: nil, options: [.usingNewMetadataOnly])
        } else {
            try install(file, at: destination)
        }
        return destination
    }

    /// The permissions of a file that replaces another: the old file's read
    /// and write bits, without any execute, set-id or sticky bit, so the new
    /// file is never more accessible than the one it replaces.
    ///
    /// - Parameter existing: The replaced file's permission bits.
    /// - Returns: `existing & 0o666`.
    static func replacementMode(_ existing: Int) -> Int {
        existing & 0o666
    }

    /// Move a file to a destination only if nothing is there: one atomic
    /// rename that refuses a taken name, or, on volumes without that (FAT and
    /// exFAT, which also have no hard links), the name is first claimed by
    /// creating an empty file there and the file then renamed over it. A
    /// failed rename removes the claim; only a crash between the two steps
    /// can leave the empty file.
    ///
    /// - Parameters:
    ///   - file: The file, on the destination's volume.
    ///   - destination: Where it goes.
    /// - Throws: `CocoaError(.fileWriteFileExists)` when the name is taken,
    ///   or the file system's error.
    public static func install(_ file: URL, at destination: URL) throws {
        if renamex_np(file.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
            return
        }
        guard errno == ENOTSUP else {
            throw fileError(errno, at: destination)
        }
        let claim: Int32 = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard claim >= 0 else {
            throw fileError(errno, at: destination)
        }
        close(claim)
        guard rename(file.path, destination.path) == 0 else {
            let code: Int32 = errno
            unlink(destination.path)
            throw fileError(code, at: destination)
        }
    }

    /// The error for a failed system call on a destination.
    ///
    /// - Parameters:
    ///   - code: The `errno` value.
    ///   - destination: The destination.
    /// - Returns: `CocoaError(.fileWriteFileExists)` for `EEXIST`, else the POSIX error.
    private static func fileError(_ code: Int32, at destination: URL) -> Error {
        if code == EEXIST {
            return CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
        }
        return POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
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
    /// Drops NULs, control characters and those that force a direction on the
    /// text after them (they make "x.exe" read "exe.x"); replaces `/`, `\\` and `:` with `_`;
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
                    if scalar.value < 0x20 || scalar.value == 0x7F || Self.forcesDirection(scalar) {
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

    /// Whether a character forces a direction on the text after it: the
    /// embeddings, overrides and isolates and what ends them.
    ///
    /// - Parameter scalar: The character.
    /// - Returns: `true` for U+202A to U+202E and U+2066 to U+2069.
    private static func forcesDirection(_ scalar: Unicode.Scalar) -> Bool {
        (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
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
