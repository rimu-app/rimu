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
        /// "4 · Activity log lines" (201:24178): a tracker list update and a failed one.
        case trackers
        /// The same, with the failure's details open.
        case trackerDetails
        /// Indexing for search by meaning: its RUNNING card and its log rows.
        case meaning
        /// The same, with the card waiting on battery.
        case meaningPaused
        /// The search model downloading (Figma 392:46123), with its log rows.
        case searchModel
        /// Undos that had to be given up: their rows under the Errors
        /// filter, the first with its details open, and the toast in the main window.
        case undoFailed
        /// "Copy for a bug report" (Figma 680:98431) over the errors and syncs of the log.
        case report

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
            case "trackers":
                self = .trackers
            case "tracker-details":
                self = .trackerDetails
            case "meaning":
                self = .meaning
            case "meaning-paused":
                self = .meaningPaused
            case "search-model":
                self = .searchModel
            case "undo-failed":
                self = .undoFailed
            case "report":
                self = .report
            default:
                // Deliberate fallback: anything else asks for no sample.
                return nil
            }
        }
    }

    /// Fill the log for a state. The frame's Personal and Work accounts are
    /// the first and second accounts (their icons match); OSS has no
    /// account here, so its rows show no icon.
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
        case .undoFailed:
            let rows: [ActivityEntry] = lostUndoEntries(
                personal: personal, oss: accounts.dropFirst(2).first ?? oss)
            log.showForSnapshot(rows)
            log.snapshotOperations = []
            log.showError(rows[0])
            model.showErrorToast(.undoLost(rows[0].text)) {}
        case .report:
            log.showForSnapshot(entries)
            log.snapshotOperations = []
            log.filter = .all
            log.report = log.reportText(operations: [], accountIDs: accounts)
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
        case .trackers, .trackerDetails:
            let rows: [ActivityEntry] = trackerEntries()
            log.showForSnapshot(rows)
            log.snapshotOperations = []
            log.filter = .all
            if state == .trackerDetails, let failure = rows.first(where: { $0.status == .error }) {
                log.toggleDetails(failure.id)
            }
        case .meaning, .meaningPaused:
            let time: Date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600 + 30 * 60)
            log.showForSnapshot([
                ActivityEvents.meaningIndexed(messages: 9_870, now: time),
                ActivityEvents.meaningFailed(reason: "could not load the embedding model", now: time.addingTimeInterval(-60)),
            ])
            let hold: PowerHold? = state == .meaningPaused ? .battery : nil
            log.snapshotOperations = [MeaningProgress(done: 12_480, total: 235_104, hold: hold).operation]
            log.filter = .all
        case .searchModel:
            let time: Date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600 + 30 * 60)
            log.showForSnapshot([
                ActivityEvents.searchModelDownloaded(bytes: 487_352_505, now: time),
                ActivityEvents.searchModelFailed(reason: "request failed: timed out", now: time.addingTimeInterval(-60)),
            ])
            log.snapshotOperations = [
                SearchModelState.downloading(done: 198_400_000, total: 487_352_505).operation
            ].compactMap { $0 }
            log.filter = .running
        }
    }

    /// The three rows of the frame with failed Undos, today at the frame's
    /// times, made by the app's own `ActivityEvents.lostUndo`.
    ///
    /// - Parameters:
    ///   - personal: The Personal account's id.
    ///   - oss: The OSS account's id.
    /// - Returns: A move, a label not removed and a label not given back.
    static func lostUndoEntries(personal: Int64, oss: Int64) -> [ActivityEntry] {
        let today: Date = Calendar.current.startOfDay(for: Date())
        /// Today at a time of the morning.
        func at(_ minute: Int, _ second: Int) -> Date {
            today.addingTimeInterval(TimeInterval(9 * 3600 + minute * 60 + second))
        }
        return [
            ActivityEvents.lostUndo(
                accountID: oss, accountName: "Rimu OSS",
                group: LostUndoGroup(
                    action: .moveBack, target: "Inbox", foundIn: "Archive",
                    subjects: ["[rimu] PR #42: IMAP IDLE reconnect with backoff"]),
                now: at(42, 20)),
            ActivityEvents.lostUndo(
                accountID: personal, accountName: "Personal",
                group: LostUndoGroup(
                    action: .removeLabel, target: "Travel", foundIn: nil, subjects: ["Your boarding pass"]),
                now: at(38, 47)),
            ActivityEvents.lostUndo(
                accountID: personal, accountName: "Personal",
                group: LostUndoGroup(
                    action: .addLabel, target: "Invoices", foundIn: nil, subjects: ["Invoice 1042", "Invoice 1043"]),
                now: at(31, 5)),
        ]
    }

    /// The tracker list frame's two rows, today at 09:30, made by the app's
    /// own `ActivityEvents.trackerList`.
    ///
    /// - Returns: The update, then the failure.
    static func trackerEntries() -> [ActivityEntry] {
        let time: Date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600 + 30 * 60)
        return [
            ActivityEvents.trackerList(
                outcome: .updated(vendors: 1204, patterns: 3100, revision: 2_026_120_200), duration: .milliseconds(800),
                now: time),
            ActivityEvents.trackerList(
                outcome: .failed(reason: "HTTP 503 from the tracker list server"), duration: .seconds(1), now: time),
        ].compactMap { $0 }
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
                time: at(9, 41, 55), accountID: oss, accountName: "Rimu OSS", status: .error, text: "Sign-in failed",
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
