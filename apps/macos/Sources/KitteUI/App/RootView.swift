import CoreSpotlight
import SwiftUI

/// The window's root: a progress state while the core opens, then the main window.
public struct RootView: View {
    /// Opens the core.
    let launcher: AppLauncher

    /// Create the root view.
    ///
    /// - Parameter launcher: The app's launcher.
    public init(launcher: AppLauncher) {
        self.launcher = launcher
    }

    /// The content for the launch state; starts launching on appear.
    public var body: some View {
        Group {
            switch launcher.state {
            case .opening:
                ProgressView("Opening mail…")
                    .font(Typography.body)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready(let model):
                MainWindow(model: model)
            case .failed(let reason):
                EmptyStateView(icon: .alert, title: "Kitte could not start", message: reason)
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .background(Palette.window)
        .tint(Palette.accent)
        .task {
            await launcher.launch()
        }
        // A result picked in Spotlight reaches SwiftUI scenes first.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            KitteAppDelegate.handle(activity)
        }
    }
}
