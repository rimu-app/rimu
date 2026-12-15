import AppKit

/// Opens the Settings window from outside SwiftUI (a compose window's
/// "Edit Templates…", development snapshots).
@MainActor
public enum SettingsOpener {
    /// Open the Settings window through the app menu's "Settings…" item
    /// (`⌘,`), or bring it forward when it is open. Does nothing when the
    /// menu has no such item (a test run).
    public static func open() {
        guard let appMenu: NSMenu = NSApp?.mainMenu?.items.first?.submenu,
            let index: Int = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," })
        else {
            return
        }
        appMenu.performActionForItem(at: index)
    }
}
