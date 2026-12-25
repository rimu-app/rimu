import Foundation
import Observation
import RimuCore

/// The words of the Templates page, the editor and the compose menu.
public enum TemplateText {
    /// The Settings page's line under its title.
    public static let paneLine: String = "Texts you write often. Insert one while writing a message."
    /// The list's last row.
    public static let add: String = "Add template"
    /// The editor's title for a new template.
    public static let newTitle: String = "New template"
    /// The editor's title for a stored template.
    public static let editTitle: String = "Edit template"
    /// The line under the editor's text.
    public static let hint: String = "Fields are filled in from the person you are writing to when the template is inserted."
    /// Said in the editor when another template has the name.
    public static let nameTaken: String = "Another template already has this name."
    /// Said in the editor when a file would take the template over the limit.
    public static let tooLarge: String = "A template can hold up to 25 MB of files."
    /// Said in the editor when the template was removed while it was edited.
    public static let gone: String = "This template was removed. Cancel and add it again."
    /// Said in the editor when a file's copy is no longer there.
    public static let fileGone: String = "A file of this template is missing. Remove it and attach it again."
    /// The compose button's tooltip and the menu's spoken name.
    public static let menuName: String = "Templates"
    /// The menu's grey line when there are no templates.
    public static let none: String = "No templates yet"
    /// The menu's command that saves the written text as a template.
    public static let saveAs: String = "Save as Template…"
    /// The menu's command that opens Settings › Templates.
    public static let edit: String = "Edit Templates…"
    /// The command palette's entry.
    public static let insert: String = "Insert Template…"
    /// The palette's line over the list of templates.
    public static let insertContext: String = "Insert a template"
    /// Why the palette's entry cannot run while nothing is written.
    public static let nothingWritten: String = "Start writing a message first"
    /// Why the palette's entry cannot run without templates.
    public static let noneYet: String = "No templates yet"
    /// The editor's link that opens the field menu.
    public static let insertField: String = "Insert Field"
    /// The editor's link that attaches files.
    public static let attachFile: String = "Attach File"

    /// The toast after a removal.
    ///
    /// - Parameter name: The template's name.
    /// - Returns: "Removed <name>".
    public static func removed(_ name: String) -> String {
        "Removed \(name)"
    }

    /// The compose line while a field is still in the message.
    ///
    /// - Parameter field: The field as written ("{first name}").
    /// - Returns: "The message still has {first name} in it."
    public static func unfilled(_ field: String) -> String {
        "The message still has \(field) in it."
    }

    /// The line under a template's name in the list: its subject and " · "
    /// when it has one, the first line of its text, and " · 1 file" or
    /// " · 3 files" when it has files.
    ///
    /// - Parameter template: The template.
    /// - Returns: The line.
    public static func summary(of template: TemplateInfo) -> String {
        let start: String = template.markdown.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let subject: String = template.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = [subject, start].filter { !$0.isEmpty }
        if !template.files.isEmpty {
            parts.append(template.files.count == 1 ? "1 file" : "\(template.files.count) files")
        }
        return parts.joined(separator: " · ")
    }

    /// The key two names are compared by: without spaces around it, letter case ignored.
    ///
    /// - Parameter name: A template's name.
    /// - Returns: The key.
    public static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Templates in the order they are listed everywhere: by name, letter case ignored.
    ///
    /// - Parameter templates: The templates.
    /// - Returns: The sorted list.
    public static func sorted(_ templates: [TemplateInfo]) -> [TemplateInfo] {
        templates.sorted { first, second in
            let (a, b): (String, String) = (nameKey(first.name), nameKey(second.name))
            return a != b ? a < b : first.id < second.id
        }
    }
}

/// The message templates for Settings › Templates, read from the core, and
/// the open template editor.
@MainActor
@Observable
public final class TemplatesModel {
    /// Every template, by name. Settable inside the module for development snapshots.
    public internal(set) var templates: [TemplateInfo] = []
    /// The template editor, while its dialog is open.
    public internal(set) var editor: TemplateEditorModel?
    /// The row drawn as if the pointer were over it (development snapshots).
    public internal(set) var snapshotHoveredID: Int64?
    /// Whether the list is a sample that `load` must leave alone (development snapshots).
    @ObservationIgnored var snapshotKeepsList: Bool = false

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// Read the templates off the main thread; a failure keeps the old list.
    ///
    /// - Returns: Why it could not be read; `nil` when it was.
    @discardableResult
    public func load() async -> Error? {
        guard !snapshotKeepsList else {
            return nil
        }
        let service: MailService = self.service
        do {
            let loaded: [TemplateInfo] = try await Background.run { try service.templates() }
            templates = TemplateText.sorted(loaded)
            return nil
        } catch {
            return error
        }
    }
}
