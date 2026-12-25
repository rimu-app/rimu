import Foundation

/// Snapshot hook for the recovery windows: `RIMU_SNAPSHOT_RECOVERY=<state>`
/// starts the app on one of them, without opening the database.
enum RecoverySnapshotSample {
    /// The states a run can show.
    enum State: String, CaseIterable {
        /// The damaged database, with a backup of today at 09:12.
        case damaged
        /// The damaged database without a backup.
        case damagedNoBackup = "damaged-no-backup"
        /// The damaged database while it is being restored.
        case restoring
        /// The damaged database after a restore that failed.
        case failed
        /// A database from a newer Rimu.
        case newer
        /// Not enough disk space.
        case disk

        /// The state a snapshot run asks for.
        ///
        /// - Parameter environment: The process environment.
        /// - Returns: The state; `nil` outside a snapshot run, or when unset or unknown.
        static func requested(environment: [String: String] = ProcessInfo.processInfo.environment) -> State? {
            guard environment["RIMU_SNAPSHOT_DIR"].map({ !$0.isEmpty }) ?? false else {
                return nil
            }
            return environment["RIMU_SNAPSHOT_RECOVERY"].flatMap(State.init(rawValue:))
        }

        /// The problem the window shows.
        var problem: StartProblem {
            switch self {
            case .damaged, .restoring, .failed:
                return .damaged(backup: BackupSnapshotSample.lastBackup)
            case .damagedNoBackup:
                return .damaged(backup: nil)
            case .newer:
                return .newerVersion
            case .disk:
                return .diskFull
            }
        }
    }
}
