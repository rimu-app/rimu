import KitteUI
import SwiftUI

/// The Kitte app: one main window over the Rust core.
@main
struct KitteApp: App {
    /// Makes `swift run` builds behave like a normal app.
    @NSApplicationDelegateAdaptor(KitteAppDelegate.self) private var appDelegate: KitteAppDelegate
    /// Opens the core and owns the window model.
    @State private var launcher: AppLauncher = AppLauncher()

    /// Bring the settings over from the app's former name before any window
    /// is made, so window positions are restored on the first launch too.
    init() {
        LegacyMigration.adoptSettingsIfNeeded()
    }

    /// The single main window and its menu commands.
    var body: some Scene {
        Window("Kitte", id: "main") {
            RootView(launcher: launcher)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            KitteCommands(launcher: launcher)
        }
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
    }
}
