import SwiftUI

/// The General pane's "Backup:" row (Figma "Settings · General", 662:97059):
/// "Last backup today at 09:12" (Body, text/primary), then "Export…" and
/// "Import…" (Secondary), 8 apart; at the text sizes where they do not fit
/// side by side the buttons go under the line. The buttons are disabled
/// while an export or an import runs.
struct BackupRow: View {
    /// The window model.
    let model: AppModel
    /// The file panels (injected for tests and snapshots).
    var panels: BackupPanels = .live

    /// Label, line and buttons.
    var body: some View {
        FormRow(title: "Backup", controlHeight: 28) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    line
                    buttons
                }
                VStack(alignment: .leading, spacing: 6) {
                    line
                        .frame(height: Metrics.scaled(28))
                    buttons
                }
            }
        }
        .task { await model.refreshLastBackup() }
        .onDisappear { model.clearBackupFailure() }
    }

    /// When the last backup was made.
    private var line: some View {
        Text(BackupText.lastBackup(model.backup.lastBackup))
            .font(Typography.body)
            .foregroundStyle(Palette.textPrimary)
            .lineLimit(1)
            .frame(height: Metrics.scaled(18))
    }

    /// "Export…" and "Import…".
    private var buttons: some View {
        HStack(spacing: 8) {
            RimuButton(title: "Export…", kind: .secondary) {
                Task { await model.exportBackup(panels: panels) }
            }
            .accessibilityLabel("Export backup")
            RimuButton(title: "Import…", kind: .secondary) {
                Task { await model.chooseBackupToImport(panels: panels) }
            }
            .accessibilityLabel("Import backup")
        }
        .disabled(model.backup.isBusy)
    }
}
