import ShideCore

/// Development aid for `SHIDE_SNAPSHOT_SEARCH_SAMPLE=<typed>:<used>[,…]`:
/// the snapshot data has no semantic index and few typos, so after the keys
/// ran a search this marks the last third of its results as found by meaning
/// alone ("Similar in meaning") and shows the given corrected words as chips,
/// in memory only.
@MainActor
enum SearchSnapshotSample {
    /// Apply the sample to the shown search results.
    ///
    /// - Parameters:
    ///   - sample: Comma-separated `typed:used` pairs; empty keeps the core's own corrections.
    ///   - model: The window model.
    static func apply(_ sample: String, to model: AppModel) {
        let corrections: [SearchCorrection] = sample.split(separator: ",").compactMap { pair in
            let parts: [Substring] = pair.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else {
                return nil
            }
            return SearchCorrection(typed: String(parts[0]), used: String(parts[1]))
        }
        let rows: Int = model.list.rows.count
        model.list.showSnapshotSample(meaningOnlyCount: rows / 3, corrections: corrections.isEmpty ? nil : corrections)
    }
}
