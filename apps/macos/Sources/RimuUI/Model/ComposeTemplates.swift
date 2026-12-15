import Foundation
import Observation
import RimuCore

/// The templates of one draft: the list its menu shows, the open menu, and
/// what the app does for the menu's two commands.
@MainActor
@Observable
public final class ComposeTemplates {
    /// The menu's line "Save as Template…".
    public static let saveAsID: String = "save-as"
    /// The menu's line "Edit Templates…".
    public static let editID: String = "edit"

    /// The templates, by name, as last read.
    public internal(set) var list: [TemplateInfo] = []
    /// Whether the Templates menu is open.
    public internal(set) var isMenuOpen: Bool = false
    /// The highlighted line of the menu.
    public internal(set) var highlighted: String?
    /// Whether an inserted template left fields about the person written to
    /// in the text because nobody was in To; they are filled when the first
    /// person is added.
    public internal(set) var waitsForRecipient: Bool = false
    /// Whether fields left in the text are filled later, when To gets its
    /// first person (not in a quick reply, whose text the box holds).
    @ObservationIgnored var fillsLater: Bool = true
    /// Opens the template editor filled from this draft ("Save as Template…").
    @ObservationIgnored var onSaveAs: (@MainActor (TemplatePrefill) -> Void)?
    /// Shows Settings › Templates ("Edit Templates…").
    @ObservationIgnored var onEdit: (@MainActor () -> Void)?
    /// Today, for the date field.
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }

    /// Create the templates of a draft.
    public init() {}

    /// The lines of the menu: the templates by name, a separator, "Save as
    /// Template…" and "Edit Templates…"; with no templates "No templates
    /// yet" in grey stands above the two commands.
    var menuRows: [TextMenuRow] {
        Self.menuRows(list)
    }

    /// The lines of the menu for a list of templates.
    ///
    /// - Parameter templates: The templates, by name.
    /// - Returns: The lines.
    static func menuRows(_ templates: [TemplateInfo]) -> [TextMenuRow] {
        let head: [TextMenuRow] =
            templates.isEmpty
            ? [.note("none", TemplateText.none)]
            : templates.map { .item(itemID($0.id), $0.name) }
        return head + [
            .separator("separator"), .item(saveAsID, TemplateText.saveAs), .item(editID, TemplateText.edit),
        ]
    }

    /// The menu line of a template.
    ///
    /// - Parameter id: The template.
    /// - Returns: The line's identity.
    static func itemID(_ id: Int64) -> String {
        "template.\(id)"
    }

    /// The lines that can be chosen, in order.
    var choosable: [String] {
        menuRows.filter { $0.kind == .item }.map(\.id)
    }
}
