import Foundation

/// Snapshot hooks for the accessibility pictures:
/// `RIMU_SNAPSHOT_INCREASE_CONTRAST=1` draws the run as with the Mac's
/// Increase Contrast on (in memory; the system setting is not touched and
/// no longer followed), and `RIMU_SNAPSHOT_THEME_FOCUS=1` gives the active
/// theme's card in Settings › Appearance keyboard focus when the pane opens;
/// `RIMU_SNAPSHOT_LIST_FOCUS=1` (or `0`) draws the list's rows as with the
/// list focused (or focus elsewhere). All act only in a snapshot run (`RIMU_SNAPSHOT_DIR` set).
extension DevSnapshot {
    /// Pin Increase Contrast on when the environment asks for it.
    ///
    /// - Parameter environment: The process environment.
    static func seedContrast(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard isSnapshotRun(environment), environment["RIMU_SNAPSHOT_INCREASE_CONTRAST"] == "1" else {
            return
        }
        DisplayContrast.shared.pin(true)
    }

    /// Whether the theme picker should focus the active card on appearing.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: `true` in a snapshot run with `RIMU_SNAPSHOT_THEME_FOCUS=1`.
    static func focusesThemeCard(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        isSnapshotRun(environment) && environment["RIMU_SNAPSHOT_THEME_FOCUS"] == "1"
    }

    /// Whether the list counts as focused for the row outlines, as a
    /// snapshot run asks: a snapshot app is not the active app, so it has no
    /// key window and SwiftUI reports no keyboard focus at all.
    /// `RIMU_SNAPSHOT_LIST_FOCUS=1` draws the list as focused, `0` as focus elsewhere.
    static let listFocusOverride: Bool? = listFocus(environment: ProcessInfo.processInfo.environment)

    /// The list focus a snapshot run asks for.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: `true` for `1`, `false` for `0`, `nil` outside a snapshot run or when unset.
    static func listFocus(environment: [String: String]) -> Bool? {
        guard isSnapshotRun(environment) else {
            return nil
        }
        switch environment["RIMU_SNAPSHOT_LIST_FOCUS"] {
        case "1":
            return true
        case "0":
            return false
        default:
            // Deliberate fallback: unset or any other value follows the real focus.
            return nil
        }
    }

    /// Whether this is a snapshot run.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: `true` when `RIMU_SNAPSHOT_DIR` is set and not empty.
    private static func isSnapshotRun(_ environment: [String: String]) -> Bool {
        environment["RIMU_SNAPSHOT_DIR"].map { !$0.isEmpty } ?? false
    }
}
