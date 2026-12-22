@testable import RimuUI

extension ComposeModel {
    /// The text the editor is to insert now, or `nil`.
    var pendingInsertion: String? {
        nextInsertion?.text
    }

    /// Say that the editor made the insertion it is to make now.
    func insertionHandled() {
        if let nextInsertion {
            insertionHandled(nextInsertion.id)
        }
    }
}

extension TemplateEditorModel {
    /// The text the text box is to insert now, or `nil`.
    var pendingInsertion: String? {
        nextInsertion?.text
    }

    /// Say that the text box made the insertion it is to make now.
    func insertionHandled() {
        if let nextInsertion {
            insertionHandled(nextInsertion.id)
        }
    }
}
