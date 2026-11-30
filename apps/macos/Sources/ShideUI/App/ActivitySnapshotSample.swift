import Foundation

/// Development snapshots only: fills the Activity log, in memory, with the
/// example rows of the Figma "12 · Activity" frames, so each state can be
/// photographed and compared with its frame. Never used in normal runs.
@MainActor
public enum ActivitySnapshotSample {
    /// The frame to reproduce.
    public enum State: CaseIterable, Sendable {
        /// "Activity": running operations and the log.
        case all
        /// "Activity · errors": the Errors filter, the sign-in error's details open.
        case errors
        /// "Activity · running only": the Running filter.
        case running
        /// "Activity, idle": nothing running, the log.
        case idle
        /// "Activity, empty": nothing running, no log.
        case empty

        /// The state for an environment value ("1" means `all`).
        ///
        /// - Parameter name: The value.
        init?(name: String) {
            switch name.lowercased() {
            case "1", "all":
                self = .all
            case "errors":
                self = .errors
            case "running":
                self = .running
            case "idle":
                self = .idle
            case "empty":
                self = .empty
            default:
                // Deliberate fallback: anything else asks for no sample.
                return nil
            }
        }
    }

    /// Fill the log for a state. The frame's Personal and Work accounts are
    /// the first and second accounts (their dot colours match); OSS has no
    /// account here, so its rows show no dot.
    ///
    /// - Parameters:
    ///   - state: The frame to reproduce.
    ///   - model: The window model.
    public static func apply(_ state: State, to model: AppModel) {
        let accounts: [Int64] = model.sidebar.accounts.map(\.id)
        let personal: Int64 = accounts.first ?? -1
        let work: Int64 = accounts.dropFirst().first ?? -2
        let oss: Int64 = -3
        let entries: [ActivityEntry] = sampleEntries(personal: personal, work: work, oss: oss)
        let operations: [ActivityOperation] = [
            ActivityOperation(accountID: work, accountName: "Work", task: .downloading, done: 18_204, total: 212_880),
            ActivityOperation(accountID: personal, accountName: "Personal", task: .indexing, done: 4_120, total: 9_870),
        ]
        let log: ActivityLog = model.activity
        switch state {
        case .all:
            log.showForSnapshot(entries)
            log.snapshotOperations = operations
            log.filter = .all
        case .errors:
            log.showForSnapshot(entries)
            log.snapshotOperations = operations
            log.filter = .errors
            if let signIn = entries.first(where: { $0.text == "Sign-in failed" }) {
                log.toggleDetails(signIn.id)
            }
        case .running:
            log.showForSnapshot(entries)
            log.snapshotOperations = operations
            log.filter = .running
        case .idle:
            log.showForSnapshot(entries)
            log.snapshotOperations = []
            log.filter = .all
        case .empty:
            log.showForSnapshot([])
            log.snapshotOperations = []
            log.filter = .all
        }
    }

    /// The frame's eight rows, today at the frame's times.
    ///
    /// - Parameters:
    ///   - personal: The Personal account's id.
    ///   - work: The Work account's id.
    ///   - oss: The OSS account's id.
    /// - Returns: The entries.
    static func sampleEntries(personal: Int64, work: Int64, oss: Int64) -> [ActivityEntry] {
        let calendar: Calendar = .current
        let today: Date = calendar.startOfDay(for: Date())
        /// Today at a time.
        func at(_ hour: Int, _ minute: Int, _ second: Int) -> Date {
            today.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60 + second))
        }
        /// A done entry.
        func done(_ time: Date, _ account: Int64, _ name: String, _ text: String, _ result: String) -> ActivityEntry {
            ActivityEntry(
                time: time, accountID: account, accountName: name, status: .done, text: text, result: result, detail: nil)
        }
        return [
            done(at(9, 42, 10), work, "Work", "New mail in Inbox", "3 messages"),
            done(at(9, 42, 8), work, "Work", "Sent 1 message", "0.6 s"),
            ActivityEntry(
                time: at(9, 41, 55), accountID: oss, accountName: "Shide OSS", status: .error, text: "Sign-in failed",
                result: nil,
                detail: ActivityErrorDetail(
                    host: "accounts.google.com", message: "invalid_grant: Token has been expired or revoked.", fixable: true)),
            done(at(9, 41, 30), personal, "Personal", "Synced Inbox", "2 new · 0.4 s"),
            done(at(9, 40, 2), work, "Work", "Archived 1 conversation", "0.3 s"),
            ActivityEntry(
                time: at(9, 38, 47), accountID: personal, accountName: "Personal", status: .error,
                text: "Couldn't reach imap.fastmail.com", result: nil,
                detail: ActivityErrorDetail(host: "imap.fastmail.com", message: "connection timed out", fixable: false)),
            done(at(9, 35, 12), work, "Work", "Indexed 1,000 messages", "2.1 s"),
            done(at(9, 30, 0), work, "Work", "Signed in", "1.2 s"),
        ]
    }
}
