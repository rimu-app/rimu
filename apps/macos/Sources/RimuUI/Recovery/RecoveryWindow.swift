import AppKit
import SwiftUI

/// The window shown instead of the main one when the database cannot be
/// opened (Figma "Recovery" 662:97630, 662:97676, 662:97710; from the App Store 702:99783): 560x220,
/// bg/surface, the lights on a 44 pt title row; the heading, the text, then
/// Quit and the way on. It gives way to the main window once the core is open.
public struct RecoveryWindow: View {
    /// The scene id used to open the window.
    public static let sceneID: String = "recovery"

    /// The app's launcher, which has the problem and runs the way on.
    let launcher: AppLauncher
    /// The app's updates ("Check for Updates").
    let updates: UpdatesModel
    /// Opens the main window.
    @Environment(\.openWindow) private var openWindow: OpenWindowAction
    /// Closes this window after that.
    @Environment(\.dismissWindow) private var dismissWindow: DismissWindowAction
    /// Places the traffic lights on the 44 pt title row.
    @State private var trafficLights: TrafficLights = TrafficLights(firstCentreX: 24, centreY: 22)

    /// Create the window content.
    ///
    /// - Parameters:
    ///   - launcher: The app's launcher.
    ///   - updates: The app's updates.
    public init(launcher: AppLauncher, updates: UpdatesModel = .shared) {
        self.launcher = launcher
        self.updates = updates
    }

    /// The problem; the window hands over to the main one when there is none.
    public var body: some View {
        Group {
            if let problem = launcher.problem {
                RecoveryView(
                    problem: problem, isWorking: launcher.isWorking, failure: launcher.restoreFailure,
                    canAct: canAct(on: problem), onQuit: { NSApp.terminate(nil) }, onAction: { act(on: problem) })
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        // 220 pt in all: 192 below the hidden title bar's 28 pt, which the content extends into.
        // What is under the 44 pt title row grows with the text size.
        .frame(width: 560, height: 16 + Metrics.scaled(176))
        .background(Palette.surface.ignoresSafeArea())
        .tint(Palette.accent)
        .background(WindowReader { window in
            trafficLights.attach(to: window)
            window?.isMovableByWindowBackground = true
        })
        .onAppear(perform: giveWayWhenSolved)
        .onChange(of: launcher.problem == nil, giveWayWhenSolved)
        .onDisappear { trafficLights.detach() }
    }

    /// Bring the main window back when there is no problem (any more).
    private func giveWayWhenSolved() {
        if launcher.problem == nil {
            WindowHandover.show(RootView.sceneID, replacing: Self.sceneID, open: openWindow, dismiss: dismissWindow)
        }
    }

    /// Whether the way on can be taken now.
    ///
    /// - Parameter problem: The problem.
    /// - Returns: `false` while it runs, and for updates where none can be checked for.
    private func canAct(on problem: StartProblem) -> Bool {
        switch problem {
        case .damaged, .diskFull:
            return !launcher.isWorking
        case .newerVersion:
            switch Distribution.current {
            case .download: return updates.canCheck
            case .appStore: return true
            }
        }
    }

    /// Restore, look for updates (in the App Store for a build from there) or try again.
    ///
    /// - Parameter problem: The problem.
    private func act(on problem: StartProblem) {
        switch problem {
        case .damaged:
            Task { await launcher.restore() }
        case .newerVersion:
            switch Distribution.current {
            case .download: updates.check()
            case .appStore: Task { await SystemPlace.appStoreUpdates.open() }
            }
        case .diskFull:
            Task { await launcher.retry() }
        }
    }
}

/// The content of the recovery window: padding 8/48/28/48 under the 44 pt
/// title row; the heading (Title, text/primary) over the text (Body,
/// text/secondary) 4 apart, then, right-aligned at the bottom, Quit
/// (Secondary) and the way on (Primary, Return), 8 apart. While it runs a
/// spinner stands before the buttons; a restore that failed says why at
/// the left (Callout, status/danger).
struct RecoveryView: View {
    /// The problem.
    let problem: StartProblem
    /// Whether the way on runs.
    let isWorking: Bool
    /// Why the last restore did not happen, if it did not.
    let failure: String?
    /// Whether the way on can be taken.
    let canAct: Bool
    /// "Quit".
    let onQuit: () -> Void
    /// The primary button.
    let onAction: () -> Void

    /// Heading, text and buttons.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(problem.title)
                    .font(Typography.title)
                    .tracking(Typography.titleTracking)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(minHeight: Metrics.scaled(22))
                    .accessibilityAddTraits(.isHeader)
                Text(problem.detail())
                    .font(Typography.body)
                    // Figma: lines 18 high.
                    .lineSpacing(Metrics.scaled(2))
                    .padding(.vertical, Metrics.scaled(1))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 18)
            HStack(spacing: 8) {
                if let failure {
                    Text(failure)
                        .font(Typography.callout)
                        .foregroundStyle(Palette.danger)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                if isWorking {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(problem.actionTitle())
                }
                RimuButton(title: "Quit", kind: .secondary, action: onQuit)
                RimuButton(title: problem.actionTitle(), kind: .primary, action: onAction)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAct)
            }
        }
        .padding(.top, 44 + 8)
        .padding(.horizontal, 48)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
