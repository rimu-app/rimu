import ShideUI
import SwiftUI

/// The Shide app: one main window over the Rust core.
@main
struct ShideApp: App {
    /// Makes `swift run` builds behave like a normal app.
    @NSApplicationDelegateAdaptor(ShideAppDelegate.self) private var appDelegate: ShideAppDelegate
    /// Opens the core and owns the window model.
    @State private var launcher: AppLauncher = AppLauncher()

    /// The single main window and its menu commands.
    var body: some Scene {
        Window("Shide", id: "main") {
            RootView(launcher: launcher)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            ShideCommands(launcher: launcher)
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
