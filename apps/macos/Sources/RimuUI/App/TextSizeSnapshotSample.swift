import Foundation

/// Snapshot hook for the text size, applied before the first picture:
/// `RIMU_SNAPSHOT_TEXT_SIZE=small` (or `default`, `large`, `larger`) sets
/// Settings › Appearance › Text size for the run, in memory only (never
/// written to the preferences). An unknown value is ignored.
extension DevSnapshot {
    /// Apply the text size the environment asks for.
    ///
    /// - Parameters:
    ///   - model: The window model.
    ///   - environment: The process environment.
    static func seedTextSize(_ model: AppModel, environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path = environment["RIMU_SNAPSHOT_DIR"], !path.isEmpty,
            let size = textSize(named: environment["RIMU_SNAPSHOT_TEXT_SIZE"])
        else { return }
        model.appearance.persistsTextSize = false
        model.appearance.textSize = size
    }

    /// The text size a snapshot variable names.
    ///
    /// - Parameter name: The variable's value, if set.
    /// - Returns: The size, or `nil` when unset or unknown.
    static func textSize(named name: String?) -> TextSize? {
        name.flatMap { TextSize(rawValue: $0.lowercased()) }
    }
}
