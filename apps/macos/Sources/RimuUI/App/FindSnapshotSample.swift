import Foundation

/// Development aid for photographing the find bar
/// (`RIMU_SNAPSHOT_FIND=<words>`, or `<words>:<n>` for the nth match):
/// opens the bar over the reading pane in front, types the words into it and
/// goes to that match, after the keys.
@MainActor
enum FindSnapshotSample {
    /// Show the find bar with some words found.
    ///
    /// - Parameters:
    ///   - sample: The `RIMU_SNAPSHOT_FIND` text.
    ///   - model: The window model.
    static func show(_ sample: String, in model: AppModel) async {
        let parts: [Substring] = sample.split(separator: ":", maxSplits: 1)
        guard let words = parts.first else {
            return
        }
        await model.perform(.findInMessage)
        let find: FindInMessageModel = model.activeReader.find
        find.setQuery(String(words))
        await find.finishedSearching()
        let steps: Int = parts.count > 1 ? (Int(parts[1]) ?? 1) - 1 : 0
        for _ in 0..<max(0, steps) {
            await find.step(by: 1)
        }
        try? await Task.sleep(for: .seconds(1))
    }
}
