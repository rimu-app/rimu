import SwiftUI

/// The "Import this backup?" dialog (Figma 662:97189), drawn over the
/// Settings window: a bg/overlay scrim and a centred `DialogPanel` with when
/// the file was made, what it holds and what is missing from it, Cancel and
/// Import. Return means Import, Esc means Cancel.
struct ImportBackupDialog: View {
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
            DialogPanel(
                title: "Import this backup?", message: BackupText.summary(of: request.contents),
                buttons: [
                    DialogButton(title: "Cancel", shortcut: .cancelAction) { model.cancelBackupImport() },
                    DialogButton(title: "Import", kind: .primary, shortcut: .defaultAction) {
                        Task { await model.confirmBackupImport() }
                    },
                ])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
    }
}
