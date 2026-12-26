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
/// files, with what stops it from being saved. While it is saved it is
/// locked: no control changes it or opens the menu.
@MainActor
@Observable
public final class TemplateEditorModel {
    /// The stored template being edited; `nil` for a new one.
    public let templateID: Int64?
    /// The name.
    public var name: String {
        get { typedName }
        set {
            if !isSaving, newValue != typedName {
                typedName = newValue
                problem = nil
            }
        }
    }
    /// `name` as stored.
    private var typedName: String
    /// The subject; may be empty.
    public var subject: String {
        get { typedSubject }
        set {
            if !isSaving {
                typedSubject = newValue
            }
        }
    }
    /// `subject` as stored.
    private var typedSubject: String
    /// The text, in Markdown.
    public var markdown: String {
        get { typedMarkdown }
        set {
            if !isSaving {
                typedMarkdown = newValue
            }
        }
    }
    /// `markdown` as stored.
    private var typedMarkdown: String
    /// The files, in order.
    public internal(set) var files: [TemplateFileInfo]
    /// What stopped the last Save or Attach File, in plain words.
    public internal(set) var problem: String?
    /// Whether a save is running: the editor is locked.
    public private(set) var isSaving: Bool = false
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
    /// Ends when every file being chosen or attached is there, or could not be.
    @ObservationIgnored private var attaching: Task<Void, Never>?
    /// How many files could not be attached.
    @ObservationIgnored private var failedFiles: Int = 0

    /// Create an editor.
    ///
    /// - Parameters:
    ///   - template: The stored template to edit; `nil` for a new one.
    ///   - prefill: What a new template starts with.
    ///   - fieldRows: The lines of the "Insert Field" menu.
    public init(template: TemplateInfo? = nil, prefill: TemplatePrefill = TemplatePrefill(), fieldRows: [TemplateFieldMenuRow]) {
        self.templateID = template?.id
        self.typedName = template?.name ?? ""
        self.typedSubject = template?.subject ?? prefill.subject
        self.typedMarkdown = template?.markdown ?? prefill.markdown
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

    /// Lock the editor for its save; an open menu closes.
    func beginSaving() {
        isSaving = true
        closeFieldMenu()
    }

    /// Take changes again: the save ended.
    func endSaving() {
        isSaving = false
    }

    /// Note files that are being chosen and attached; Save waits for them.
    ///
    /// - Parameter task: Asks for them and attaches them.
    func beginAttaching(_ task: Task<Void, Never>) {
        let earlier: Task<Void, Never>? = attaching
        attaching = Task {
            await earlier?.value
            await task.value
        }
    }

    /// Files were chosen: what was wrong before is over, except during a save, which it may still stop.
    func filesChosen() {
        if !isSaving {
            problem = nil
        }
    }

    /// Wait for the files being chosen and attached.
    ///
    /// - Returns: `false` when one of them could not be; `problem` says why.
    func filesAttached() async -> Bool {
        let failed: Int = failedFiles
        await attaching?.value
        return failedFiles == failed
    }

    /// Add a file's kept copy to the list, also when it comes during a save.
    /// Another file's problem stays.
    ///
    /// - Parameter file: The file.
    func add(_ file: TemplateFileInfo) {
        files.append(file)
        heldKeys.insert(file.key)
    }

    /// Say that a file could not be attached.
    ///
    /// - Parameter problem: Why.
    func attachingFailed(_ problem: String) {
        failedFiles += 1
        self.problem = problem
    }

    /// Take a file off the list (its chip's "Remove", Delete).
    ///
    /// - Parameter key: The file's key.
    public func removeFile(_ key: String) {
        guard !isSaving else {
            return
        }
        files.removeAll { $0.key == key }
        problem = nil
    }

    /// Open or close the "Insert Field" menu; it opens on its first line.
    public func toggleFieldMenu() {
        guard !isSaving else {
            return
        }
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
        guard !isSaving, let chosen = field ?? highlightedField else {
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
