import Foundation

/// A question over a dimmed window. Each window has its own, with its own
/// answer: a question never takes the place of another one, nor does its answer.
enum WindowQuestion: Equatable {
    /// What to do about a draft that is not saved, at a quit.
    case quit(QuitQuestion)
    /// Whether to delete a folder.
    case folderDelete(FolderDeleteRequest)
    /// Whether to delete mail for good.
    case deletion(DeletionRequest)
}

extension AppModel {
    /// The question on a window's screen. When a quit asks while another
    /// question is open, that one is there again after the quit's answer.
    ///
    /// - Parameter window: The window.
    /// - Returns: The question; `nil` when the window has none, or is closed.
    func question(in window: MailWindow) -> WindowQuestion? {
        switch window {
        case .main:
            guard isOpen(window) else {
                return nil
            }
            if let question = quitQuestion.question {
                return .quit(question)
            }
            if let request = folderDelete {
                return .folderDelete(request)
            }
        case .message:
            break
        }
        return deletionRequest(in: window).map(WindowQuestion.deletion)
    }

    /// A window closed: its questions are answered with Cancel, and one that
    /// is still counted for, or that a command given in it would lead to,
    /// does not come, there or in another window; nor is an editor waited
    /// for that was opened in it (`EditorsAhead`). A quit that waits for its
    /// answer asks again when the window is back.
    ///
    /// - Parameter window: The window.
    func leaveQuestions(of window: MailWindow) {
        questions.drop(in: window)
        editors.leave(window)
        cancelDeletion(in: window)
        switch window {
        case .main:
            cancelFolderDelete()
            mainWindowClosed()
        case .message:
            break
        }
    }
}
