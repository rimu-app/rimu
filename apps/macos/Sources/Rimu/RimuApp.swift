import RimuUI
import SwiftUI

/// The Rimu app: one main window over the Rust core, plus its secondary windows.
@main
struct RimuApp: App {
    /// Makes `swift run` builds behave like a normal app.
    @NSApplicationDelegateAdaptor(RimuAppDelegate.self) private var appDelegate: RimuAppDelegate
    /// Opens the core and owns the window model.
    @State private var launcher: AppLauncher = AppLauncher()
    /// The stored shortcut preset (`KeymapSettings`), read here so the menus
    /// carry its keys from launch and are rebuilt when it changes. A
    /// snapshot run has preferences of its own.
    @AppStorage(KeymapSettings.presetKey, store: SnapshotMode.preferences) private var presetName: String = KeymapPreset.gmail.rawValue

    /// Bring the settings over from the app's former name before any window
    /// is made, so window positions are restored on the first launch too. A
    /// snapshot run leaves the settings alone and ends here when it was not
    /// given a data directory of its own.
    init() {
        SnapshotMode.exitIfRefused()
        if !SnapshotMode.isOn() {
            LegacyMigration.adoptSettingsIfNeeded()
        }
    }

    /// The main window and its menu commands, then the recovery, onboarding,
    /// settings, activity, compose, message and message source windows.
    var body: some Scene {
        Window("Rimu", id: RootView.sceneID) {
            RootView(launcher: launcher)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            RimuCommands(launcher: launcher, preset: KeymapPreset(rawValue: presetName) ?? .gmail)
        }
        Window("Rimu", id: RecoveryWindow.sceneID) {
            RecoveryWindow(launcher: launcher)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        // It opens by itself only: no item in the Window menu.
        .commandsRemoved()
        Window("Add Account", id: OnboardingWindow.sceneID) {
            OnboardingWindow(launcher: launcher)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        Window("Settings", id: SettingsView.sceneID) {
            SettingsView(launcher: launcher)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        Window("Activity", id: ActivityWindow.sceneID) {
            ActivityWindow(launcher: launcher)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 900, height: 620)
        WindowGroup("New Message", for: UUID.self) { $id in
            ComposeRoot(launcher: launcher, id: id)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 760)
        WindowGroup("Message", id: MessageWindowRoot.sceneID, for: UUID.self) { $id in
            MessageWindowRoot(launcher: launcher, id: id)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 904, height: 860)
        WindowGroup("Message Source", id: MessageSourceRoot.sceneID, for: UUID.self) { $id in
            MessageSourceRoot(launcher: launcher, id: id)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 904, height: 760)
    }
}
