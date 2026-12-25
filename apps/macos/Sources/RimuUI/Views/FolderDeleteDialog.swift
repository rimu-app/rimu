import SwiftUI

/// The delete confirmation for a label or folder (Figma "Label, delete
/// confirmation" 523:63154 and "Delete confirmation" on the states board),
/// drawn over the main window (`ConfirmationDialog`); the body has a blank
/// line before the rules sentence.
struct FolderDeleteDialog: View {
    /// The main window model.
    let model: AppModel
    /// The folder asked about.
    let request: FolderDeleteRequest

    /// The dialog.
    var body: some View {
        ConfirmationDialog(
            title: request.title, message: request.body, confirmTitle: "Delete",
            cancel: { model.cancelFolderDelete() },
            confirm: { Task { await model.confirmFolderDelete() } },
            handleKey: { model.handleFolderDeleteKey($0) })
    }
}
