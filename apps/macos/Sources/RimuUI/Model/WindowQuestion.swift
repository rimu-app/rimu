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
    /// - Parameter windowID: A message window; `nil` for the main window.
    /// - Returns: The question; `nil` when the window has none.
    func question(inMessageWindow windowID: UUID?) -> WindowQuestion? {
        if windowID == nil {
            if let question = quitQuestion.question {
                return .quit(question)
            }
            if let request = folderDelete {
                return .folderDelete(request)
            }
        }
        return deletionRequest(inMessageWindow: windowID).map(WindowQuestion.deletion)
    }

    /// A window closed: its questions are answered with Cancel, and one that
    /// is still counted for does not come. A quit that waits for its answer
    /// asks again when the window is back.
    ///
    /// - Parameter windowID: A message window; `nil` for the main window.
    func leaveQuestions(ofMessageWindow windowID: UUID?) {
        questions.drop(in: windowID)
        cancelDeletion(inMessageWindow: windowID)
        if windowID == nil {
            cancelFolderDelete()
        }
    }
}
