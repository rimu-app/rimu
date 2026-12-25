import SwiftUI

/// The confirmation before mail is deleted for good (Figma "Trash, Empty
/// Trash confirmation" 662:95545, and "Delete for Good asks first" on the
/// states board), over the window the command was given in.
struct DeletionDialog: View {
    /// The main window model.
    let model: AppModel
    /// The question.
    let request: DeletionRequest

    /// The dialog.
    var body: some View {
        ConfirmationDialog(
            title: request.title, message: request.body, confirmTitle: request.confirmTitle,
            cancel: { model.cancelDeletion(inMessageWindow: request.windowID) },
            confirm: { model.startConfirmedDeletion(request) },
            handleKey: { model.handleDeletionKey($0, inMessageWindow: request.windowID) }
        )
        .id(request.id)
    }
}
