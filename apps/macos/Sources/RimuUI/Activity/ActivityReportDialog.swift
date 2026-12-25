import SwiftUI

/// "Copy for a bug report" (Figma 680:98431), over the Activity window: the
/// text as it will be copied, and what is not in it. Return copies; Esc or a
/// click on the scrim closes it without.
struct ActivityReportDialog: View {
    /// The text to copy.
    let report: String
    /// Puts the text on the pasteboard.
    let copy: @MainActor (String) -> Void
    /// Closes the dialog.
    let close: @MainActor () -> Void

    /// The dialog.
    var body: some View {
        ConfirmationDialog(
            title: "Copy for a bug report", preview: report, message: "Addresses, servers and subjects are left out.",
            buttons: [
                DialogButton(title: "Cancel", action: close),
                DialogButton(title: "Copy", kind: .primary, action: copyAndClose),
            ],
            cancel: close, handleKey: handleKey)
    }

    /// Copy the text and close.
    private func copyAndClose() {
        copy(report)
        close()
    }

    /// A key while the dialog is open.
    ///
    /// - Parameter key: The key.
    /// - Returns: Whether the key was taken; the arrows are not.
    private func handleKey(_ key: PaletteKey) -> Bool {
        switch key {
        case .run:
            copyAndClose()
            return true
        case .close:
            close()
            return true
        case .up, .down:
            return false
        }
    }
}
