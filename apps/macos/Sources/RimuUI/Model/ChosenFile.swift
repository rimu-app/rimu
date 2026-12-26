import Foundation

/// Where a file is prepared before it takes the place the person chose in a
/// save panel or dropped it on, so that a failure leaves what was there.
///
/// That is a hidden folder beside it, on the same volume. In the App Sandbox
/// (the App Store build) only the chosen file may be written, nothing beside
/// it, so the file is prepared in the folder the system offers for
/// replacing it instead.
enum ChosenFile {
    /// Make an empty folder to prepare a file in.
    ///
    /// - Parameter destination: The chosen file; it need not exist.
    /// - Returns: The folder, which the caller removes.
    /// - Throws: The file system's error when neither place can be used.
    static func stagingFolder(for destination: URL) throws -> URL {
        do {
            return try folder(in: destination.deletingLastPathComponent())
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {
            return try replacementFolder(for: destination)
        }
    }

    /// Make a hidden folder that only the user can open.
    ///
    /// - Parameter parent: The folder it goes in.
    /// - Returns: The new folder.
    /// - Throws: The file system's error.
    static func folder(in parent: URL) throws -> URL {
        let folder: URL = parent.appendingPathComponent(".rimu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Make the folder the system offers for replacing a file.
    ///
    /// - Parameter destination: The file.
    /// - Returns: The new folder, on the file's volume.
    /// - Throws: The file system's error.
    static func replacementFolder(for destination: URL) throws -> URL {
        try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
    }

    /// Prepare a file in the system's replacement folder and move it to its
    /// place with its own permissions, replacing what is there.
    ///
    /// - Parameters:
    ///   - destination: The chosen file.
    ///   - write: Writes the file at the location it is given.
    /// - Returns: What `write` returned.
    /// - Throws: What `write` threw, or the file system's error; the
    ///   destination is then unchanged.
    static func replace<Result>(_ destination: URL, write: (URL) throws -> Result) throws -> Result {
        let folder: URL = try replacementFolder(for: destination)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file: URL = folder.appendingPathComponent("download", isDirectory: false)
        let result: Result = try write(file)
        if (try? destination.checkResourceIsReachable()) == true {
            _ = try FileManager.default.replaceItemAt(
                destination, withItemAt: file, backupItemName: nil, options: [.usingNewMetadataOnly])
        } else {
            try AttachmentSession.install(file, at: destination)
        }
        return result
    }
}
