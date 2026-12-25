import CoreSpotlight
import SwiftUI

/// The window's root: a progress state while the core opens, then the main
/// window. When the core cannot be opened for a reason with a way on, the
/// recovery window opens and closes this one.
public struct RootView: View {
    /// The scene id of the main window.
    public static let sceneID: String = "main"

    /// Opens the core.
    let launcher: AppLauncher
    /// Opens the recovery window.
    @Environment(\.openWindow) private var openWindow: OpenWindowAction
    /// Closes this window after that.
    @Environment(\.dismissWindow) private var dismissWindow: DismissWindowAction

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
            case .problem:
                // The recovery window takes this one's place.
                Color.clear
            case .ready(let model):
                MainWindow(model: model)
            case .failed(let reason):
                EmptyStateView(icon: .alert, title: "Rimu could not start", message: reason)
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .background(Palette.window)
        .tint(Palette.accent)
        .task {
            await launcher.launch()
        }
        .onAppear(perform: giveWayToProblem)
        .onChange(of: launcher.problem != nil, giveWayToProblem)
        // A result picked in Spotlight reaches SwiftUI scenes first.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            RimuAppDelegate.handle(activity)
        }
    }

    /// Show the recovery window in this one's place while the core cannot be opened.
    private func giveWayToProblem() {
        if launcher.problem != nil {
            WindowHandover.show(RecoveryWindow.sceneID, replacing: Self.sceneID, open: openWindow, dismiss: dismissWindow)
        }
    }
}
