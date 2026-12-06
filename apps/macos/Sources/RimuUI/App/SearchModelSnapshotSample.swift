import Foundation

/// Development snapshots only: `RIMU_SNAPSHOT_SEARCH_MODEL=<state>` shows
/// the "Search by meaning" row of Settings › General in a state of the
/// Figma frames (392:46012, 392:46048, 392:46085), in memory only: no
/// preference is written, nothing is downloaded and the core is not touched.
@MainActor
enum SearchModelSnapshotSample {
    /// The states that can be shown.
    enum State: String, CaseIterable {
        /// The switch off.
        case off
        /// The switch on, the model downloading: "Downloading model · 198 MB of 487 MB".
        case downloading
        /// The switch on, the download failed: the caption and "Retry".
        case failed
        /// The switch on, the model on disk: no caption.
        case on

        /// What the row shows in this state.
        var row: SearchByMeaningRowState {
            switch self {
            case .off:
                return SearchByMeaningRowState(isOn: false, state: nil)
            case .downloading:
                return SearchByMeaningRowState(isOn: true, state: .downloading(done: 198_400_000, total: 487_352_505))
            case .failed:
                return SearchByMeaningRowState(isOn: true, state: .failed)
            case .on:
                return SearchByMeaningRowState(isOn: true, state: nil)
            }
        }
    }

    /// Pin the row to the state the environment asks for, if any.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        guard let name = environment["RIMU_SNAPSHOT_SEARCH_MODEL"], let state = State(rawValue: name) else {
            return
        }
        model.activity.snapshotSearchByMeaning = state.row
    }
}
