import Foundation
import RimuCore

/// The wording of folder management (Figma "35 · Folder management"): the
/// delete confirmation, the toasts, the failure notices and the name field.
/// Gmail accounts say "label", others "folder". Pure.
public enum FolderDeleteText {
    /// The kind's word in a sentence: "label" or "folder".
    ///
    /// - Parameter isLabel: Whether the account has labels (Gmail).
    /// - Returns: The word.
    static func noun(isLabel: Bool) -> String {
        isLabel ? "label" : "folder"
    }

    /// The kind's word starting a sentence: "Label" or "Folder".
    ///
    /// - Parameter isLabel: Whether the account has labels (Gmail).
    /// - Returns: The word.
    static func capitalNoun(isLabel: Bool) -> String {
        isLabel ? "Label" : "Folder"
    }

    /// The name a new row starts with, all of it selected: "New Label" or "New Folder".
    ///
    /// - Parameter isLabel: Whether the account has labels (Gmail).
    /// - Returns: The name.
    public static func newName(isLabel: Bool) -> String {
        "New \(capitalNoun(isLabel: isLabel))"
    }

    /// What the name field is called for VoiceOver, after the saved
    /// searches' "Name of …": "Name of the new label", "Name of Receipts".
    ///
    /// - Parameters:
    ///   - renaming: The name of the folder being renamed, or `nil` for a new one.
    ///   - isLabel: Whether the account has labels (Gmail).
    /// - Returns: The label.
    public static func fieldLabel(renaming: String?, isLabel: Bool) -> String {
        guard let renaming else {
            return "Name of the new \(noun(isLabel: isLabel))"
        }
        return "Name of \(renaming)"
    }

    /// The dialog's title: 'Delete the label “Receipts”?'.
    ///
    /// - Parameters:
    ///   - name: The folder's own name.
    ///   - isLabel: Whether the account has labels (Gmail).
    /// - Returns: The title.
    public static func title(name: String, isLabel: Bool) -> String {
        "Delete the \(noun(isLabel: isLabel)) “\(name)”?"
    }

    /// The dialog's body: what goes with the folder, then (after a blank
    /// line) the rules that stop working.
    ///
    /// Folder: "Its 128 conversations are deleted from the server. This
    /// can’t be undone.", with subfolders 'Its subfolder “Acme” and 342
    /// conversations are deleted …' (several: "Its 3 subfolders and …").
    /// Label: "Its 128 conversations lose this label and stay in All
    /// Mail.", then 'Its sublabel “Acme” is deleted too.' (several: "Its 3
    /// sublabels are deleted too."). Rules: "2 rules move mail to this
    /// folder. They stop working until you pick another folder." (a label:
    /// "2 rules add this label. They stop working until you pick another
    /// label.").
    ///
    /// - Parameters:
    ///   - summary: What the delete takes with it.
    ///   - isLabel: Whether the account has labels (Gmail).
    /// - Returns: The body; empty when the folder holds nothing.
    public static func body(_ summary: FolderDeleteSummary, isLabel: Bool) -> String {
        let main: String? = isLabel ? labelSentence(summary) : folderSentence(summary)
        let rules: String? = rulesSentence(summary.rules, isLabel: isLabel)
        return [main, rules].compactMap { $0 }.joined(separator: "\n\n")
    }

    /// "1 conversation", "128 conversations".
    ///
    /// - Parameter count: The number of conversations.
    /// - Returns: The phrase.
    static func conversations(_ count: UInt64) -> String {
        count == 1 ? "1 conversation" : "\(count) conversations"
    }

    /// The subfolders as a phrase: 'subfolder “Acme”' for one, "3 subfolders" for several.
    ///
    /// - Parameters:
    ///   - names: The subfolders' names.
    ///   - word: "subfolder" or "sublabel".
    /// - Returns: The phrase, or `nil` for none.
    static func subfolders(_ names: [String], word: String) -> String? {
        switch names.count {
        case 0:
            return nil
        case 1:
            return "\(word) “\(names[0])”"
        default:
            return "\(names.count) \(word)s"
        }
    }

    /// The folder sentence: what is deleted from the server with it.
    ///
    /// - Parameter summary: What the delete takes with it.
    /// - Returns: The sentence, or `nil` for a folder with nothing in it.
    private static func folderSentence(_ summary: FolderDeleteSummary) -> String? {
        let folders: String? = subfolders(summary.subfolders, word: "subfolder")
        let mail: String? = summary.conversations == 0 ? nil : conversations(summary.conversations)
        let parts: [String] = [folders, mail].compactMap { $0 }
        guard !parts.isEmpty else {
            return nil
        }
        // One thing alone takes "is"; two, or a number above one, take "are".
        let isOne: Bool = parts.count == 1 && (summary.subfolders.count == 1 || summary.conversations == 1)
        return "Its \(parts.joined(separator: " and ")) \(isOne ? "is" : "are") deleted from the server. This can’t be undone."
    }

    /// The label sentences: its conversations keep their mail, its sublabels go.
    ///
    /// - Parameter summary: What the delete takes with it.
    /// - Returns: The sentences, or `nil` for a label with nothing on it.
    private static func labelSentence(_ summary: FolderDeleteSummary) -> String? {
        var sentences: [String] = []
        if summary.conversations == 1 {
            sentences.append("Its 1 conversation loses this label and stays in All Mail.")
        } else if summary.conversations > 1 {
            sentences.append("Its \(conversations(summary.conversations)) lose this label and stay in All Mail.")
        }
        if let labels = subfolders(summary.subfolders, word: "sublabel") {
            sentences.append("Its \(labels) \(summary.subfolders.count == 1 ? "is" : "are") deleted too.")
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// The rules sentence.
    ///
    /// - Parameters:
    ///   - count: The rules that file mail into the folder.
    ///   - isLabel: Whether the account has labels (Gmail).
    /// - Returns: The sentences, or `nil` for none.
    private static func rulesSentence(_ count: UInt64, isLabel: Bool) -> String? {
        let noun: String = noun(isLabel: isLabel)
        switch (count, isLabel) {
        case (0, _):
            return nil
        case (1, true):
            return "1 rule adds this label. It stops working until you pick another \(noun)."
        case (1, false):
            return "1 rule moves mail to this folder. It stops working until you pick another \(noun)."
        case (_, true):
            return "\(count) rules add this label. They stop working until you pick another \(noun)."
        case (_, false):
            return "\(count) rules move mail to this folder. They stop working until you pick another \(noun)."
        }
    }

    /// The toast after a create: 'Label “New Label” created'.
    ///
    /// - Parameters:
    ///   - name: The new folder's own name.
    ///   - isLabel: Whether the account has labels (Gmail).
    /// - Returns: The toast text.
    public static func created(_ name: String, isLabel: Bool) -> String {
        "\(capitalNoun(isLabel: isLabel)) “\(name)” created"
    }

    /// The toast after a rename: 'Renamed to “Receipts 2026”'.
    ///
    /// - Parameter name: The new own name.
    /// - Returns: The toast text.
    public static func renamed(_ name: String) -> String {
        "Renamed to “\(name)”"
    }

    /// The toast after a move: '“Acme” moved into “Suppliers”', or '“Acme” moved to the top level'.
    ///
    /// - Parameters:
    ///   - name: The folder's own name.
    ///   - parent: Its new parent's own name, or `nil` for the top level.
    /// - Returns: The toast text.
    public static func moved(_ name: String, into parent: String?) -> String {
        guard let parent else {
            return "“\(name)” moved to the top level"
        }
        return "“\(name)” moved into “\(parent)”"
    }

    /// The notice after a move failed: "Move failed: <reason>", for a taken
    /// name "Move failed: a label with this name already exists here".
    ///
    /// - Parameters:
    ///   - error: Why it failed.
    ///   - isLabel: Whether the account has labels (Gmail).
    /// - Returns: The notice.
    static func moveFailed(_ error: Error, isLabel: Bool) -> String {
        if case RimuError.MailboxExists = error {
            return failed(.move, reason: "a \(noun(isLabel: isLabel)) with this name already exists here")
        }
        return failed(.move, reason: ErrorText.describe(error))
    }

    /// The toast after "Sort A to Z": "Labels sorted A to Z" or "Folders sorted A to Z".
    ///
    /// - Parameter isLabel: Whether the account has labels (Gmail).
    /// - Returns: The toast text.
    static func sorted(isLabel: Bool) -> String {
        "\(capitalNoun(isLabel: isLabel))s sorted A to Z"
    }

    /// The first row of the picker for a move: "Top level of Work".
    ///
    /// - Parameter account: The account's name as the app shows it.
    /// - Returns: The title.
    static func topLevel(of account: String) -> String {
        "Top level of \(account)"
    }

    /// The toast after a delete: 'Folder “Receipts” deleted'.
    ///
    /// - Parameters:
    ///   - name: The folder's own name.
    ///   - isLabel: Whether the account has labels (Gmail).
    /// - Returns: The toast text.
    public static func deleted(_ name: String, isLabel: Bool) -> String {
        "\(capitalNoun(isLabel: isLabel)) “\(name)” deleted"
    }

    /// The notice after the server refused: "Rename failed: <reason>".
    ///
    /// - Parameters:
    ///   - operation: What failed.
    ///   - reason: The error's message.
    /// - Returns: The notice.
    public static func failed(_ operation: FolderOperation, reason: String) -> String {
        "\(operation.title) failed: \(reason)"
    }
}

/// What was being done to a folder, for the failure notice.
public enum FolderOperation: CaseIterable, Sendable {
    /// Creating one.
    case create
    /// Renaming one.
    case rename
    /// Moving one into another or to the top level.
    case move
    /// Deleting one.
    case delete

    /// The word starting the notice.
    public var title: String {
        switch self {
        case .create:
            return "Create"
        case .rename:
            return "Rename"
        case .move:
            return "Move"
        case .delete:
            return "Delete"
        }
    }
}
