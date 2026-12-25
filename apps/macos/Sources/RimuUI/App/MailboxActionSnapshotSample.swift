import RimuCore

/// Snapshot aid for the commands on a whole mailbox: carries one out as its
/// menu would, on the data directory of the snapshot run (use a copy).
@MainActor
enum MailboxActionSnapshotSample {
    /// The states `RIMU_SNAPSHOT_MAILBOX_ACTION` names.
    enum State: String, CaseIterable {
        /// "Mark All as Read" on the shown mailbox, for its toast.
        case markRead = "mark-read"
    }

    /// Show the state `RIMU_SNAPSHOT_MAILBOX_ACTION` asks for, if any.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The main window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let state = environment["RIMU_SNAPSHOT_MAILBOX_ACTION"].flatMap(State.init(rawValue:)) else {
            return
        }
        switch state {
        case .markRead:
            if let scope = model.shownMailboxScope {
                await model.markAllRead(in: scope)
            }
        }
    }
}
