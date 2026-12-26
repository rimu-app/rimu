import Foundation
import RimuCore

/// Backup and import over the real core.
extension RimuMailService {
    /// Forwards to `Rimu.exportBackup(path:)`. The core prepares the file
    /// beside its place, which the App Sandbox refuses; the backup is then
    /// prepared where the system allows it (`ChosenFile`).
    ///
    /// - Parameter path: The file to write.
    /// - Returns: What the file holds.
    /// - Throws: `BackupFailure` when it was not written.
    public func exportBackup(to path: String) throws -> BackupContents {
        do {
            return try core.exportBackup(path: path)
        } catch let refused as BackupFailure {
            guard case .NoPermission = refused else {
                throw refused
            }
            do {
                return try ChosenFile.replace(URL(fileURLWithPath: path)) { try core.exportBackup(path: $0.path) }
            } catch let failure as BackupFailure {
                throw failure
            } catch {
                throw refused
            }
        }
    }

    /// Forwards to the core's `backupSummary(path:)`.
    ///
    /// - Parameter path: The file.
    /// - Returns: What it holds.
    /// - Throws: `BackupFailure` when it cannot be used.
    public func backupContents(of path: String) throws -> BackupContents {
        try backupSummary(path: path)
    }

    /// Forwards to `Rimu.importBackup(path:)`.
    ///
    /// - Parameter path: The file.
    /// - Returns: What was added, and the accounts to sign in to.
    /// - Throws: `BackupFailure` when nothing was imported.
    public func importBackup(from path: String) throws -> ImportResult {
        try core.importBackup(path: path)
    }

    /// Forwards to the core's `automaticBackups(dataDir:)`.
    ///
    /// - Returns: When the newest automatic backup was made; `nil` when
    ///   there is none or the data directory is not known.
    public func lastAutomaticBackup() -> Date? {
        dataDirectory.flatMap { automaticBackups(dataDir: $0.path).first }.map(\.date)
    }
}

extension AutomaticBackupInfo {
    /// When the backup was made.
    var date: Date {
        Date(timeIntervalSince1970: TimeInterval(createdAt))
    }
}
