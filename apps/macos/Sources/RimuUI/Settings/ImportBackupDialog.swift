import SwiftUI

/// The "Import this backup?" dialog (Figma 662:97189), drawn over the
/// Settings window: a bg/overlay scrim and a centred 402 pt panel (padding
/// 20 inside a 1 pt border/subtle, 8 apart, radius 12, bg/elevated, the
/// Popover shadow): the title (Headline), when the file was made and what it
/// holds (Callout, text/secondary), then Cancel (Secondary) and Import
/// (Primary), right-aligned 8 apart, 10 below the text. Return means
/// Import, Esc means Cancel.
struct ImportBackupDialog: View {
    /// The panel's width (Figma 402, its border included).
    static let width: CGFloat = 402

    /// The window model.
    let model: AppModel
    /// The file and what it holds.
    let request: BackupImportRequest

    /// Scrim and panel.
    var body: some View {
        ZStack {
            Palette.overlay
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityHidden(true)
            panel
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
    }

    /// The panel.
    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Import this backup?")
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(BackupText.summary(of: request.contents))
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                RimuButton(title: "Cancel", kind: .secondary) { model.cancelBackupImport() }
                    .keyboardShortcut(.cancelAction)
                RimuButton(title: "Import", kind: .primary) {
                    Task { await model.confirmBackupImport() }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 20 inside the 1 pt border, which Figma counts in the size.
        .padding(21)
        .frame(width: Metrics.scaled(Self.width), alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
    }
}
