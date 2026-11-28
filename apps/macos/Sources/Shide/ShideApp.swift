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
        .defaultSize(width: 1280, height: 800)
        .commands {
            ShideCommands(launcher: launcher)
        }
    }
}
