import AppKit
import SwiftUI

/// The first row of the General pane, "Default mail app:": the button "Make
/// Rimu the Default" while another app opens `mailto:` links (Figma
/// 477:56192), the plain text "Rimu is the default" once Rimu does (Figma
/// 477:56285). The change takes effect at once: macOS does not ask. The state
/// is read again whenever the app comes forward, as the default can be
/// changed elsewhere. In a run without a bundle (`swift run`) the button is
/// shown disabled: the system has nothing to register. A build from the App
/// Store may not make itself the default: it says where to choose it, with a
/// link there (Figma 702:99537).
struct DefaultMailAppRow: View {
    /// Whether Rimu is the Mac's mail app.
    let mailApp: DefaultMailApp

    /// Label and state.
    var body: some View {
        FormRow(title: "Default mail app") {
            if mailApp.isDefault {
                Text("Rimu is the default")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(30))
            } else if !Distribution.current.canBecomeDefaultMailApp {
                mailSettingsPointer
            } else {
                SettingsButton(title: "Make Rimu the Default") {
                    Task { await mailApp.makeDefault() }
                }
                .disabled(!mailApp.canMakeDefault)
            }
        }
        .onAppear { mailApp.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            mailApp.refresh()
        }
    }

    /// "Choose Rimu in" (Body, text/primary) and the link "Mail › Settings ›
    /// General" (Body Medium, text/accent).
    private var mailSettingsPointer: some View {
        HStack(spacing: 0) {
            Text("Choose Rimu in ")
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
            Button("Mail › Settings › General") {
                Task { await SystemPlace.mailGeneralSettings.open() }
            }
            .buttonStyle(.plain)
            .font(Typography.bodyMedium)
            .foregroundStyle(Palette.textAccent)
            .accessibilityLabel("Mail Settings")
            .accessibilityAddTraits(.isLink)
        }
        .lineLimit(1)
        .frame(height: Metrics.scaled(30))
    }
}
