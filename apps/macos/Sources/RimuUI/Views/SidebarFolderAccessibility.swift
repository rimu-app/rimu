import SwiftUI

/// Gives a sidebar row with a menu its accessibility actions: the
/// menu's enabled lines ("Mark All as Read", "New Label Inside…", "Rename", "Delete…"; "New
/// Folder…" on a header), each acting on that row as the menu would, and
/// Show Menu, which opens the menu over the row. A label row also has "Move
/// Up" and "Move Down" where it can go one place that way in its level. VoiceOver goes back to the
/// row when the delete confirmation it opened closes. Nothing is drawn and
/// no click or key changes; the row's own label, value and default action stay.
struct SidebarFolderAccessibility: ViewModifier {
    /// The main window model.
    let model: AppModel
    /// The row.
    let subject: RowMenuSubject
    /// The label row, when it is one.
    var label: LabelRow? = nil

    /// Where the row is in its window, for the menu Show Menu opens.
    @State private var anchor: RowAnchor = RowAnchor()

    /// The row with its actions.
    ///
    /// - Parameter content: The row.
    /// - Returns: The row with an invisible anchor behind it and its actions.
    func body(content: Content) -> some View {
        let row: RowMenuSubject = subject
        let items: [RowMenuItem] = model.rowAccessibilityActions(for: row)
        let model: AppModel = self.model
        let anchor: RowAnchor = self.anchor
        let label: LabelRow? = self.label
        return content
            .background(RowAnchorView(anchor: anchor))
            .accessibilityActions {
                ForEach(items, id: \.self) { item in
                    Button(item.title) {
                        model.startRowAccessibilityAction(item, on: row, at: anchor.menuPoint)
                    }
                }
                if let label {
                    ForEach(label.moves, id: \.self) { move in
                        Button(move.title) { model.moveLabel(label, by: move) }
                    }
                }
            }
            .accessibilityAction(.showMenu) {
                model.openRowMenu(row, at: anchor.menuPoint)
            }
            .menuOpenerAccessibility(isOpen: isDeleteOpen)
    }

    /// Whether the delete confirmation is open for this row's folder.
    private var isDeleteOpen: Bool {
        switch subject {
        case .folder(.folder(_, let mailboxID)):
            return model.folderDelete?.mailboxID == mailboxID
        case .folder(.role), .folder(.labelGroup), .folder(.folderList), .folder(.account), .smartMailbox, .conversation,
            .child, .outgoing, .savedSearch:
            return false
        }
    }
}

extension View {
    /// Give a sidebar row its folder menu's accessibility actions (`SidebarFolderAccessibility`).
    ///
    /// - Parameters:
    ///   - model: The main window model.
    ///   - subject: The row.
    ///   - label: The label row, when it is one: it can also move up and down in its level.
    /// - Returns: The row.
    func sidebarFolderAccessibility(model: AppModel, subject: FolderMenuSubject, label: LabelRow? = nil) -> some View {
        modifier(SidebarFolderAccessibility(model: model, subject: .folder(subject), label: label))
    }

    /// Give a sidebar row its menu's accessibility actions (`SidebarFolderAccessibility`).
    ///
    /// - Parameters:
    ///   - model: The main window model.
    ///   - subject: The row.
    /// - Returns: The row.
    func sidebarRowAccessibility(model: AppModel, subject: RowMenuSubject) -> some View {
        modifier(SidebarFolderAccessibility(model: model, subject: subject))
    }
}
