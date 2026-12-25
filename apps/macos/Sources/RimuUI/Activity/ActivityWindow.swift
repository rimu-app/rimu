import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Activity window (Figma "12 · Activity"): 900x620 by default,
/// bg/window, no system title bar. A 44 pt title bar with the title centred
/// (Headline), the filter bar, the scrolling body, and the footer. Shows
/// what mailbox work is running, what finished and what failed.
public struct ActivityWindow: View {
    /// The window's scene id.
    public static let sceneID: String = "activity"

    /// The app's launcher, which owns the window model.
    let launcher: AppLauncher
    /// Places the traffic lights on the 44 pt title bar, 18 from the left.
    @State private var trafficLights: TrafficLights = TrafficLights(firstCentreX: 24, centreY: 22)

    /// Create the view.
    ///
    /// - Parameter launcher: The app's launcher.
    public init(launcher: AppLauncher) {
        self.launcher = launcher
    }

    /// Title bar, filter bar, body and footer.
    public var body: some View {
        VStack(spacing: 0) {
            titleBar
            if let model = launcher.model {
                ActivityFilterBar(log: model.activity, accounts: model.sidebar.accounts, onCopy: { copyLog(model) })
                ActivityLogView(model: model, onCopyDetails: copyDetails)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                ActivityFooter(
                    storage: model.activity.storage, messageCount: model.activity.messageCount,
                    canReport: model.activity.showsAnything(operations: model.activityOperations),
                    onReport: { model.activity.report = reportText(model) }, onExport: { exportLog(model) }
                )
                    .task { await model.trackActivityWindow() }
            } else {
                EmptyStateView(icon: .refresh, title: "Activity is available once mail is open")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.window)
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if let log = launcher.model?.activity, let report = log.report {
                ActivityReportDialog(report: report, copy: Self.copy, close: { log.report = nil })
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .background(WindowReader { window in trafficLights.attach(to: window) })
        .tint(Palette.accent)
    }

    /// The 44 pt title bar: "Activity" (Headline, text/primary) centred.
    private var titleBar: some View {
        Text("Activity")
            .font(Typography.headline)
            .foregroundStyle(Palette.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: Metrics.scaled(44))
    }

    /// Copy what the window shows as plain text.
    ///
    /// - Parameter model: The window model.
    private func copyLog(_ model: AppModel) {
        Self.copy(model.activity.visibleText(operations: model.activityOperations))
    }

    /// What the window shows, for a bug report.
    ///
    /// - Parameter model: The window model.
    /// - Returns: The text, without names, addresses and servers.
    private func reportText(_ model: AppModel) -> String {
        model.activity.reportText(operations: model.activityOperations, accountIDs: model.sidebar.accounts.map(\.id))
    }

    /// Copy an error's details (account and host, then the raw message).
    ///
    /// - Parameter entry: The error entry.
    private func copyDetails(_ entry: ActivityEntry) {
        Self.copy(ActivityFormat.detailText(entry))
    }

    /// Put text on the general pasteboard.
    ///
    /// - Parameter text: The text.
    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Save what the window shows, the text Copy log copies, as a text file
    /// through the standard save panel.
    ///
    /// - Parameter model: The window model.
    private func exportLog(_ model: AppModel) {
        let text: String = model.activity.visibleText(operations: model.activityOperations)
        let panel: NSSavePanel = NSSavePanel()
        panel.nameFieldStringValue = "Rimu Activity.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else {
                return
            }
            Task { @MainActor in
                await model.saveActivityText(text, to: url)
            }
        }
    }
}
