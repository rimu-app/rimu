import SwiftUI

/// The question of a quit that found a draft not saved (Figma 680:98375),
/// over the main window: Quit Anyway, Cancel and Try Again, the default.
/// Return tries again; Esc or a click on the scrim cancels the quit.
struct QuitQuestionDialog: View {
    /// Takes the answer.
    let model: QuitQuestionModel
    /// The question.
    let question: QuitQuestion

    /// The dialog.
    var body: some View {
        ConfirmationDialog(
            title: question.title, message: question.reason,
            buttons: [
                DialogButton(title: "Quit Anyway") { model.answer(.quitAnyway) },
                DialogButton(title: "Cancel") { model.answer(.cancel) },
                DialogButton(title: "Try Again", kind: .primary) { model.answer(.tryAgain) },
            ],
            cancel: { model.answer(.cancel) },
            handleKey: { model.handleKey($0) }
        )
        .id(question.id)
    }
}
