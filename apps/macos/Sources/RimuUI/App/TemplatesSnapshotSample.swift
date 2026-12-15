import Foundation
import RimuCore

/// The samples for snapshot runs of the Templates page, the template editor
/// and the compose window's Templates menu (Figma section "39 · Templates"),
/// in memory only: nothing is written to the store.
///
/// With `RIMU_SNAPSHOT_SETTINGS=templates`, `RIMU_SNAPSHOT_TEMPLATES` is
/// `list` (the frame's four templates), `empty`, `hover:<n>` (row n under
/// the pointer), `editor` (the editor on "Meeting follow-up"), `new`,
/// `fields` (the editor with fields and a file), `menu` (the same with the
/// "Insert Field" menu open) or `taken` (the name problem). On its own,
/// `RIMU_SNAPSHOT_COMPOSE_TEMPLATES` opens a compose window with the
/// Templates menu open: `1` with the four templates, `empty` with none.
@MainActor
enum TemplatesSnapshotSample {
    /// The frame's file.
    static let file: TemplateFileInfo = TemplateFileInfo(
        filename: "price-list-2027.pdf", mime: "application/pdf", size: 96_000, key: "sample")

    /// The text of the frame "Template editor, fields and files".
    static let fieldsText: String =
        "Hi {first name},\n\nThanks for your time today. Here is what we agreed:\n\n- \n- \n\nThe price list is attached.\n\n{my first name}"

    /// The frame's templates, in its order.
    static let templates: [TemplateInfo] = [
        TemplateInfo(
            id: 2, name: "Invoice received", subject: "",
            markdown: "Thanks, the invoice arrived. I will pay it within 14 days.", files: []),
        TemplateInfo(
            id: 3, name: "Meeting follow-up", subject: "Notes from our meeting",
            markdown: "Thanks for your time today. Here is what we agreed:\n\n- \n- ", files: []),
        TemplateInfo(
            id: 4, name: "Out this week", subject: "", markdown: "I am away until Monday and will answer then.", files: []),
        TemplateInfo(
            id: 1, name: "Intro call", subject: "", markdown: "Happy to talk. Here are a few times that work for me:",
            files: []),
    ]

    /// Show the Templates page in the state the environment names.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) {
        let state: String = environment["RIMU_SNAPSHOT_TEMPLATES"] ?? "list"
        model.templates.snapshotKeepsList = true
        model.templates.templates = state == "empty" ? [] : templates
        if state.hasPrefix("hover:"), let row = Int(state.dropFirst(6)), templates.indices.contains(row) {
            model.templates.snapshotHoveredID = templates[row].id
        }
        switch state {
        case "editor":
            model.beginEditTemplate(3)
        case "new":
            model.beginAddTemplate()
        case "fields", "menu":
            model.beginAddTemplate(prefill: TemplatePrefill(subject: "Notes from our meeting", markdown: fieldsText))
            model.templates.editor?.name = "Meeting follow-up"
            model.templates.editor?.add(file)
            if state == "menu" {
                model.templates.editor?.toggleFieldMenu()
            }
        case "taken":
            model.beginAddTemplate()
            model.templates.editor?.name = "intro call"
            model.templates.editor?.subject = ""
            model.templates.editor?.markdown = "Hello"
            model.templates.editor?.problem = TemplateText.nameTaken
        default:
            // The list alone.
            break
        }
    }

    /// Open a compose window with the Templates menu open.
    ///
    /// - Parameters:
    ///   - model: The window model.
    ///   - empty: Whether there are no templates.
    static func openComposeMenu(in model: AppModel, empty: Bool) {
        FormattingSnapshotSample.openCompose(in: model)
        guard let compose = model.compose.models.values.first else {
            return
        }
        compose.templates.list = empty ? [] : TemplateText.sorted(templates)
        compose.templates.highlighted = compose.templates.choosable.first
        compose.templates.isMenuOpen = true
    }
}
