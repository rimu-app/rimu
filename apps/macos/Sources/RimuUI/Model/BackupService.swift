import Foundation
import RimuCore

/// Backup and import, as the UI asks them of the mail core: what exists only
/// on this Mac (accounts, rules, templates, drafts and so on) written to a
/// file, and read from one. Every method may block; call off the main thread.
public protocol BackupService: AnyObject, Sendable {
    /// Write a backup to a file the user chose, replacing one of that name.
    ///
    /// - Parameter path: The file.
    /// - Returns: What the file holds.
    /// - Throws: `BackupFailure` when it was not written.
    func exportBackup(to path: String) throws -> BackupContents

    /// Look into a backup file without putting anything anywhere.
    ///
    /// - Parameter path: The file.
    /// - Returns: What it holds.
    /// - Throws: `BackupFailure` when it cannot be used.
    func backupContents(of path: String) throws -> BackupContents

    /// Add what a backup file holds and this Mac does not.
    ///
    /// - Parameter path: The file.
    /// - Returns: What was added, and the accounts to sign in to.
    /// - Throws: `BackupFailure` when nothing was imported.
    func importBackup(from path: String) throws -> ImportResult

    /// When the newest backup Rimu made by itself was made.
    ///
    /// - Returns: The time, or `nil` when there is none.
    func lastAutomaticBackup() -> Date?
}
