import Foundation

/// The file panels the Appearance pane uses, injected so tests need no UI.
public struct ThemePanels {
    /// Ask for a theme file to import (an open panel for .json); `nil` when cancelled.
    public let chooseFile: @MainActor () async -> URL?
    /// Ask where to save an exported theme, suggesting a file name; `nil` when cancelled.
    public let chooseSaveLocation: @MainActor (String) async -> URL?

    /// Create panels.
    ///
    /// - Parameters:
    ///   - chooseFile: The open panel.
    ///   - chooseSaveLocation: The save panel.
    public init(
        chooseFile: @escaping @MainActor () async -> URL?,
        chooseSaveLocation: @escaping @MainActor (String) async -> URL?
    ) {
        self.chooseFile = chooseFile
        self.chooseSaveLocation = chooseSaveLocation
    }
}

/// The wording of theme changes.
public enum ThemeText {
    /// The undo toast after a theme was removed.
    ///
    /// - Parameter name: The theme's name.
    /// - Returns: "Removed <name>".
    public static func removed(_ name: String) -> String {
        "Removed \(name)"
    }
}

extension AppModel {
    /// Apply the Mode and the active theme to every window (and the app's
    /// appearance, unless a snapshot run forces one).
    public func applyAppearance() {
        appearance.apply(theme: themes.active, forcesAppearance: !DevSnapshot.overridesAppearance())
    }

    /// Choose the Mode (System, Light, Dark) and apply it.
    ///
    /// - Parameter mode: The Mode.
    public func setAppearanceMode(_ mode: AppearanceMode) {
        appearance.mode = mode
        applyAppearance()
    }

    /// Choose the text size (Small, Default, Large, Larger) and apply it to
    /// every window at once.
    ///
    /// - Parameter size: The text size.
    public func setTextSize(_ size: TextSize) {
        appearance.textSize = size
        applyAppearance()
    }

    /// Apply a theme (a click on its card).
    ///
    /// - Parameter name: The theme's name.
    public func selectTheme(_ name: String) {
        themes.select(name)
        applyAppearance()
    }

    /// Remove an imported theme and offer undo ("Removed <name>"); removing
    /// the selected theme switches to the default.
    ///
    /// - Parameter name: The theme's name.
    public func removeTheme(_ name: String) {
        guard let removed = themes.remove(name) else { return }
        applyAppearance()
        undo.present(UndoOffer(kind: .themeRemoved(removed), label: ThemeText.removed(name)))
    }

    /// Undo a theme removal: the theme comes back, and the selection when it was selected.
    ///
    /// - Parameter removed: The removal.
    /// - Returns: Whether it was taken back; a notice says why not.
    func restoreTheme(_ removed: RemovedTheme) -> Bool {
        do {
            try themes.restore(removed)
        } catch {
            notice = "Undo failed: \(ErrorText.describe(error))"
            return false
        }
        applyAppearance()
        return true
    }

    /// Import a theme file (from the open panel or a drop); a success selects
    /// the new theme, a failure shows the banner.
    ///
    /// - Parameter url: The file.
    public func importTheme(from url: URL) {
        guard themes.importFile(at: url) != nil else { return }
        applyAppearance()
    }

    /// Ask for a theme file with the open panel and import it.
    ///
    /// - Parameter panels: The panels.
    public func importThemeWithPanel(_ panels: ThemePanels) async {
        guard let url = await panels.chooseFile() else { return }
        importTheme(from: url)
    }

    /// Save the active theme as "<name>.json" where the save panel says.
    ///
    /// - Parameter panels: The panels.
    /// - Returns: Whether a file was written.
    @discardableResult
    public func exportThemeWithPanel(_ panels: ThemePanels) async -> Bool {
        guard let url = await panels.chooseSaveLocation(themes.exportFileName) else { return false }
        do {
            try themes.exportActive().write(to: url, options: .atomic)
            return true
        } catch {
            notice = "Couldn't save \(url.lastPathComponent): \(ErrorText.describe(error))"
            return false
        }
    }
}
