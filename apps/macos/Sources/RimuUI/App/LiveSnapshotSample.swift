import RimuCore

/// Development aid for `RIMU_SNAPSHOT_LIVE=offline` (or `connecting`): the
/// snapshot data's live connection is healthy, so after the keys this
/// reports, in memory only, that the first account's connection dropped
/// ("Offline, retrying in 40 s") and, for `connecting`, that it is trying
/// again ("Connecting…"), to photograph the status line's offline row.
@MainActor
enum LiveSnapshotSample {
    /// The state of the live connection to show.
    enum State: String, CaseIterable {
        /// Dropped, waiting to reconnect.
        case offline
        /// Dropped, an attempt to reconnect under way.
        case connecting
    }

    /// Show the sample named in the environment, if any.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        guard let name = environment["RIMU_SNAPSHOT_LIVE"], let state = State(rawValue: name),
            let account = model.sidebar.accounts.first
        else {
            return
        }
        // Recorded as the state only, so nothing is written to the activity log.
        model.push.record(.pushDisconnected(accountId: account.id, error: "snapshot sample", retryIn: 40))
        switch state {
        case .offline:
            return
        case .connecting:
            model.push.record(.pushConnecting(accountId: account.id))
        }
    }
}
