import Foundation
import Observation
import RimuCore

/// A backup file the user chose to import, for the "Import this backup?" dialog.
public struct BackupImportRequest: Equatable, Sendable {
    /// The file.
    public let url: URL
    /// What it holds.
    public let contents: BackupContents
}

/// Asks where a backup goes and which one to import. The panels are injected
/// so that tests and snapshots show none.
@MainActor
public struct BackupPanels {
    /// Asks for a file to import; `nil` when cancelled.
    public let chooseFile: @MainActor () async -> URL?
    /// Asks where to save, given a suggested file name; `nil` when cancelled.
    public let chooseSaveLocation: @MainActor (String) async -> URL?

    /// Create the panels.
    ///
    /// - Parameters:
    ///   - chooseFile: Asks for a file to import.
    ///   - chooseSaveLocation: Asks where to save, given a suggested name.
    public init(
        chooseFile: @escaping @MainActor () async -> URL?, chooseSaveLocation: @escaping @MainActor (String) async -> URL?
    ) {
        self.chooseFile = chooseFile
        self.chooseSaveLocation = chooseSaveLocation
    }
}

/// What the app shows about backups: the General pane's Backup row and its
/// failures, the import dialog, the banner about held messages, and the
/// accounts an import added that still have to be signed in to. The work is
/// in `AppModel+Backup.swift`.
@MainActor
@Observable
public final class BackupModel {
    /// When the newest automatic backup was made, once known.
    public internal(set) var lastBackup: Date?
    /// Whether an export or an import runs.
    public internal(set) var isBusy: Bool = false
    /// The last failure, shown at the top of the General pane until the next
    /// attempt or until the pane is left.
    public internal(set) var failure: BannerContent?
    /// What the last export or import left out, shown there for as long.
    public internal(set) var omission: BannerContent?
    /// What a recovery could not put back, shown over the list until the
    /// user goes to another mailbox.
    public internal(set) var recoveryLoss: BannerContent?
    /// The open import dialog, if any.
    public internal(set) var importRequest: BackupImportRequest?
    /// How many messages an import or a recovery put into the Outbox, until
    /// the Outbox is shown.
    public internal(set) var heldMessages: Int = 0
    /// Development snapshots only: the sample time stays.
    @ObservationIgnored var pinsLastBackup: Bool = false
    /// Accounts of an import whose sign-in form is still to open.
    @ObservationIgnored var signInQueue: [Int64] = []
    /// The servers an imported file names, by account id, until the account
    /// is signed in to. Only ever put into the form for the user to check:
    /// a file must not decide where a password goes.
    @ObservationIgnored var proposedServers: [Int64: ServerInfo] = [:]

    /// Create the model, showing nothing.
    public init() {}
}
