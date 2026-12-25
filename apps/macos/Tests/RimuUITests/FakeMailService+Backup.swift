import Foundation
import RimuCore
import RimuUI

/// The backups of the in-memory `MailService`: what a file is said to hold,
/// what an import is said to do, and the calls made.
final class FakeBackupStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The error every call throws, if set.
    private var failure: BackupFailure?
    /// What a file holds.
    private var contents: BackupContents = FakeBackupStore.contents()
    /// What an import does, besides `onImport`.
    private var result: ImportResult = FakeBackupStore.result()
    /// Called by an import, outside the lock: adds what the file holds.
    private var importHook: (@Sendable () -> Void)?
    /// When the newest automatic backup was made.
    private var newest: Date?
    /// The calls in order ("export /path").
    private var called: [String] = []

    /// The calls in order: "export", "look" or "import" with the path.
    var calls: [String] {
        lock.withLock { called }
    }

    /// Make every call fail, or stop failing.
    ///
    /// - Parameter error: The error to throw; `nil` to succeed again.
    func fail(with error: BackupFailure?) {
        lock.withLock { failure = error }
    }

    /// Say what a file holds.
    ///
    /// - Parameter contents: The contents.
    func setContents(_ contents: BackupContents) {
        lock.withLock { self.contents = contents }
    }

    /// Say when the newest automatic backup was made.
    ///
    /// - Parameter date: The time; `nil` for no backup.
    func setLastBackup(_ date: Date?) {
        lock.withLock { newest = date }
    }

    /// Say what an import does.
    ///
    /// - Parameters:
    ///   - result: What it reports.
    ///   - hook: Adds what the file holds to the fake.
    func onImport(_ result: ImportResult, _ hook: (@Sendable () -> Void)? = nil) {
        lock.withLock {
            self.result = result
            importHook = hook
        }
    }

    /// Record a call; throws the failure if one is set.
    ///
    /// - Parameter call: The call.
    private func record(_ call: String) throws {
        try lock.withLock {
            called.append(call)
            if let failure {
                throw failure
            }
        }
    }

    /// Look into or write a file.
    ///
    /// - Parameter call: The call to record.
    /// - Returns: What the file holds.
    func read(_ call: String) throws -> BackupContents {
        try record(call)
        return lock.withLock { contents }
    }

    /// Import a file.
    ///
    /// - Parameter path: The file.
    /// - Returns: What `onImport` was told.
    func runImport(_ path: String) throws -> ImportResult {
        try record("import \(path)")
        let (result, hook): (ImportResult, (@Sendable () -> Void)?) = lock.withLock { (self.result, importHook) }
        hook?()
        return result
    }

    /// When the newest automatic backup was made.
    var lastBackup: Date? {
        lock.withLock { newest }
    }

    /// How many of each thing, all others none.
    ///
    /// - Returns: The numbers.
    static func counts(
        rules: UInt32 = 0, templates: UInt32 = 0, signatures: UInt32 = 0, savedSearches: UInt32 = 0, drafts: UInt32 = 0,
        outbox: UInt32 = 0, accounts: UInt32 = 0
    ) -> BackupCounts {
        BackupCounts(
            accounts: accounts, signatures: signatures, aliases: 0, rules: rules, templates: templates, snoozes: 0,
            savedSearches: savedSearches, blockedSenders: 0, trustedSenders: 0, unsubscribeRequests: 0, inviteAnswers: 0,
            drafts: drafts, outbox: outbox, pgpKeys: 0, settings: 0)
    }

    /// What a file holds.
    ///
    /// - Parameters:
    ///   - createdAt: When it was made.
    ///   - counts: The numbers.
    ///   - omittedFiles: The files that are not in it.
    ///   - without: What is lost with them.
    /// - Returns: The contents.
    static func contents(
        createdAt: Date = Date(timeIntervalSince1970: 1_797_000_000), counts: BackupCounts = counts(),
        omittedFiles: [OmittedFile] = [], without: BackupLosses = BackupLosses()
    ) -> BackupContents {
        BackupContents(
            createdAt: Int64(createdAt.timeIntervalSince1970), appVersion: "1.0", accounts: [], counts: counts, fileBytes: 0,
            missingFiles: UInt32(omittedFiles.count), omittedFiles: omittedFiles, without: without)
    }

    /// What an import did.
    ///
    /// - Parameters:
    ///   - added: What was added.
    ///   - accounts: The accounts to sign in to.
    ///   - lost: What could not be put back.
    /// - Returns: The report.
    static func result(
        added: BackupCounts = counts(), accounts: [AccountToSignIn] = [], lost: BackupLosses = BackupLosses()
    ) -> ImportResult {
        ImportResult(
            createdAt: 0, added: added, alreadyThere: counts(), unusable: 0, missingFiles: 0, rulesSwitchedOff: 0,
            rulesWithoutFolder: 0, snoozesWaiting: 0, accountsToSignIn: accounts, lost: lost)
    }
}

extension FakeMailService {
    /// Record an export and say what the file holds.
    ///
    /// - Parameter path: The file.
    /// - Returns: The contents set in the store.
    func exportBackup(to path: String) throws -> BackupContents {
        try backupStore.read("export \(path)")
    }

    /// Say what a file holds.
    ///
    /// - Parameter path: The file.
    /// - Returns: The contents set in the store.
    func backupContents(of path: String) throws -> BackupContents {
        try backupStore.read("look \(path)")
    }

    /// Record an import and do what the store was told.
    ///
    /// - Parameter path: The file.
    /// - Returns: The report set in the store.
    func importBackup(from path: String) throws -> ImportResult {
        try backupStore.runImport(path)
    }

    /// When the store says the newest automatic backup was made.
    ///
    /// - Returns: The time, or `nil`.
    func lastAutomaticBackup() -> Date? {
        backupStore.lastBackup
    }
}
