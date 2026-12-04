import Foundation

/// Snapshot hooks for themes, applied before the first picture. The
/// selection they make is kept in memory only (never written to the
/// preferences):
/// `RIMU_SNAPSHOT_THEME_IMPORT=<file.json>` imports that theme file through
/// the normal import (it is copied into `<data>/themes`, so use a data copy)
/// and selects it; `RIMU_SNAPSHOT_THEME=<name>` then selects a theme by name
/// (`Rimu`, `Solarized`, `Catppuccin`, `Monokai`, `Mono`, an imported name);
/// `RIMU_SNAPSHOT_THEME_FAILED=<file name>` shows the import-failed banner
/// "Couldn't read <file name>" / "It isn't a Rimu theme file." (`missing:`
/// before the name gives "It is missing colours.").
extension DevSnapshot {
    /// Apply the theme hooks the environment asks for.
    ///
    /// - Parameters:
    ///   - model: The window model.
    ///   - environment: The process environment.
    static func seedThemes(_ model: AppModel, environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path = environment["RIMU_SNAPSHOT_DIR"], !path.isEmpty else { return }
        model.themes.persistsSelection = false
        if let file = environment["RIMU_SNAPSHOT_THEME_IMPORT"], !file.isEmpty {
            model.themes.importFile(at: URL(fileURLWithPath: (file as NSString).expandingTildeInPath))
        }
        if let name = environment["RIMU_SNAPSHOT_THEME"], !name.isEmpty {
            model.themes.select(name)
        }
        if let failed = environment["RIMU_SNAPSHOT_THEME_FAILED"], !failed.isEmpty {
            let missing: Bool = failed.hasPrefix("missing:")
            let fileName: String = missing ? String(failed.dropFirst("missing:".count)) : failed
            model.themes.showImportFailure(
                ThemeImportFailure(fileName: fileName, failure: missing ? .missingColours : .notAThemeFile))
        }
    }
}
