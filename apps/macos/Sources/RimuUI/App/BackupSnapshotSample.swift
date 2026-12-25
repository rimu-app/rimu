import Foundation
import RimuCore

/// Snapshot hook for backups: `RIMU_SNAPSHOT_BACKUP=<state>` shows a state in
/// memory; no file is written or read. Use the first three with
/// `RIMU_SNAPSHOT_SETTINGS=general`.
enum BackupSnapshotSample {
    /// The states a run can show.
    enum State: String, CaseIterable {
        /// The Backup row with a backup of today at 09:12.
        case row
        /// The row and the import dialog.
        case dialog = "import"
        /// The row and a failed import.
        case failed
        /// Three held messages: the banner over the list.
        case banner
    }

    /// Today at 09:12.
    static var lastBackup: Date? {
        Calendar.current.date(bySettingHour: 9, minute: 12, second: 0, of: Date())
    }

    /// Show the state the environment asks for, if any.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    @MainActor
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let state = environment["RIMU_SNAPSHOT_BACKUP"].flatMap(State.init(rawValue:)) else {
            return
        }
        model.backup.lastBackup = lastBackup
        model.backup.pinsLastBackup = true
        switch state {
        case .row:
            break
        case .dialog:
            model.backup.importRequest = BackupImportRequest(
                url: URL(fileURLWithPath: "/Rimu backup.rimubackup"), contents: contents)
        case .failed:
            model.backup.failure = BannerContent(
                kind: .danger, title: "Couldn't read Rimu backup.rimubackup",
                detail: BackupFailure.BackupDamaged(message: "").reason, action: "")
        case .banner:
            let account: Int64 = model.sidebar.accounts.first?.id ?? -1
            model.outbox.showForSnapshot((1...3).map { held(-$0, account: account) }, summaries: [:], selected: nil)
            model.backup.heldMessages = 3
        }
    }

    /// A message held in the Outbox.
    ///
    /// - Parameters:
    ///   - id: Its id.
    ///   - account: The sending account.
    /// - Returns: The entry.
    private static func held(_ id: Int64, account: Int64) -> OutboxEntry {
        OutboxEntry(
            id: id, accountId: account, fromAddress: "", subject: "Re: Q1 roadmap draft", recipients: ["anna@example.com"],
            status: .failed, error: "It may have been delivered already", attempts: 1, queuedAt: 0, notBefore: 0,
            lastAttempt: nil)
    }

    /// The backup of the Figma frame: 12 Dec 2026 with 12 rules, 8
    /// templates, 3 signatures, 5 saved searches and 2 drafts.
    private static var contents: BackupContents {
        let made: Date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 9)) ?? Date()
        return BackupContents(
            createdAt: Int64(made.timeIntervalSince1970), appVersion: "1.0", accounts: [],
            counts: BackupCounts(
                accounts: 0, signatures: 3, aliases: 0, rules: 12, templates: 8, snoozes: 0, savedSearches: 5,
                blockedSenders: 0, trustedSenders: 0, unsubscribeRequests: 0, inviteAnswers: 0, drafts: 2, outbox: 0,
                pgpKeys: 0, settings: 0),
            fileBytes: 0, missingFiles: 0)
    }
}
