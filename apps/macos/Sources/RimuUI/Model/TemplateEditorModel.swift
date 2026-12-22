import Foundation
import Observation
import RimuCore

/// What a new template starts with ("Save as Template…" fills it from a message).
public struct TemplatePrefill: Equatable, Sendable {
    /// The subject.
    public var subject: String
    /// The text.
    public var markdown: String

    /// Create a prefill.
    ///
    /// - Parameters:
    ///   - subject: The subject.
    ///   - markdown: The text.
    public init(subject: String = "", markdown: String = "") {
        self.subject = subject
        self.markdown = markdown
    }
}

/// One line of the editor's "Insert Field" menu.
public struct TemplateFieldMenuRow: Equatable, Identifiable, Sendable {
    /// The field.
    public let field: TemplateField
    /// The grey example at the right ("Anna").
    public let example: String
    /// Whether a separator line is drawn above the row.
    public let startsGroup: Bool

    /// Identifies the row by its field.
    public var id: TemplateField {
        field
    }
}

/// The template editor (Settings › Templates › "Add template", "Edit", and
/// "Save as Template…"): the name, the optional subject, the text and the
/// files, with what stops it from being saved.
@MainActor
@Observable
public final class TemplateEditorModel {
    /// The stored template being edited; `nil` for a new one.
    public let templateID: Int64?
    /// The name.
    public var name: String {
        didSet {
            if name != oldValue {
                problem = nil
            }
        }
    }
    /// The subject; may be empty.
    public var subject: String
    /// The text, in Markdown.
    public var markdown: String
    /// The files, in order.
    public internal(set) var files: [TemplateFileInfo]
    /// What stopped the last Save or Attach File, in plain words.
    public internal(set) var problem: String?
    /// Whether a save is running.
    public internal(set) var isSaving: Bool = false
    /// Whether the "Insert Field" menu is open.
    public internal(set) var showsFieldMenu: Bool = false
    /// The highlighted row of that menu.
    public internal(set) var highlightedField: TemplateField?
    /// The fields the text box is to insert at its cursor and has not yet.
    private var insertions: EditorInsertions = EditorInsertions()
    /// The insertion the text box is to make now, or `nil`.
    public var nextInsertion: EditorInsertion? {
        insertions.next
    }
    /// Counted up to give the text box the keyboard again.
    public internal(set) var focusToken: Int = 0
    /// The lines of the "Insert Field" menu.
    public let fieldRows: [TemplateFieldMenuRow]
    /// The keys of every file the editor ever held (their copies are kept while it is open).
    @ObservationIgnored public private(set) var heldKeys: Set<String>

    /// Create an editor.
    ///
    /// - Parameters:
    ///   - template: The stored template to edit; `nil` for a new one.
    ///   - prefill: What a new template starts with.
    ///   - fieldRows: The lines of the "Insert Field" menu.
    public init(template: TemplateInfo? = nil, prefill: TemplatePrefill = TemplatePrefill(), fieldRows: [TemplateFieldMenuRow]) {
        self.templateID = template?.id
        self.name = template?.name ?? ""
        self.subject = template?.subject ?? prefill.subject
        self.markdown = template?.markdown ?? prefill.markdown
        self.files = template?.files ?? []
        self.heldKeys = Set((template?.files ?? []).map(\.key))
        self.fieldRows = fieldRows
    }

    /// "New template" or "Edit template".
    public var title: String {
        templateID == nil ? TemplateText.newTitle : TemplateText.editTitle
    }

    /// Whether Save is available: a name and a text, and no save running.
    public var canSave: Bool {
        !isSaving && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// How many bytes the files take together.
    public var fileBytes: UInt64 {
        files.reduce(0) { $0 + $1.size }
    }

    /// Add a file's kept copy to the list.
    ///
    /// - Parameter file: The file.
    func add(_ file: TemplateFileInfo) {
        files.append(file)
        heldKeys.insert(file.key)
        problem = nil
    }

    /// Take a file off the list (its chip's "Remove", Delete).
    ///
    /// - Parameter key: The file's key.
    public func removeFile(_ key: String) {
        files.removeAll { $0.key == key }
        problem = nil
    }

    /// Open or close the "Insert Field" menu; it opens on its first line.
    public func toggleFieldMenu() {
        showsFieldMenu.toggle()
        highlightedField = showsFieldMenu ? fieldRows.first?.field : nil
    }

    /// Close the "Insert Field" menu.
    public func closeFieldMenu() {
        showsFieldMenu = false
        highlightedField = nil
    }

    /// Highlight a line of the menu (the pointer).
    ///
    /// - Parameter field: The line's field.
    public func highlightField(_ field: TemplateField) {
        highlightedField = field
    }

    /// Move the menu's highlight (the arrows), stopping at its ends.
    ///
    /// - Parameter delta: Steps; positive moves down.
    public func moveFieldHighlight(by delta: Int) {
        guard !fieldRows.isEmpty else {
            return
        }
        let current: Int = fieldRows.firstIndex { $0.field == highlightedField } ?? (delta > 0 ? -1 : fieldRows.count)
        highlightedField = fieldRows[min(max(current + delta, 0), fieldRows.count - 1)].field
    }

    /// Put a field at the text's cursor (a line of the menu, Return on the highlighted one).
    ///
    /// - Parameter field: The field; `nil` takes the highlighted one.
    public func insertField(_ field: TemplateField? = nil) {
        guard let chosen = field ?? highlightedField else {
            return
        }
        closeFieldMenu()
        insertions.add(chosen.token)
        focusToken += 1
    }

    /// The text box made an insertion.
    ///
    /// - Parameter id: Which one.
    public func insertionHandled(_ id: UUID) {
        insertions.made(id)
    }
}
