import SwiftUI

/// Gives a sidebar row with the folder menu its accessibility actions: the
/// menu's enabled lines ("New Label Inside…", "Rename", "Delete…"; "New
/// Folder…" on a header), each acting on that row as the menu would, and
/// Show Menu, which opens the menu over the row. VoiceOver goes back to the
/// row when the delete confirmation it opened closes. Nothing is drawn and
/// no click or key changes; the row's own label, value and default action stay.
struct SidebarFolderAccessibility: ViewModifier {
    /// The main window model.
    let model: AppModel
    /// The row.
    let subject: FolderMenuSubject

    /// Where the row is in its window, for the menu Show Menu opens.
    @State private var anchor: RowAnchor = RowAnchor()

    /// The row with its actions.
    ///
    /// - Parameter content: The row.
    /// - Returns: The row with an invisible anchor behind it and its actions.
    func body(content: Content) -> some View {
        let row: RowMenuSubject = .folder(subject)
        let items: [RowMenuItem] = model.rowAccessibilityActions(for: row)
        let model: AppModel = self.model
        let anchor: RowAnchor = self.anchor
        return content
            .background(RowAnchorView(anchor: anchor))
            .accessibilityActions {
                ForEach(items, id: \.self) { item in
                    Button(item.title) {
                        Task { await model.performRowAccessibilityAction(item, on: row, at: anchor.menuPoint) }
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
        case .folder(_, let mailboxID):
            return model.folderDelete?.mailboxID == mailboxID
        case .role, .folderList, .account:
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
    /// - Returns: The row.
    func sidebarFolderAccessibility(model: AppModel, subject: FolderMenuSubject) -> some View {
        modifier(SidebarFolderAccessibility(model: model, subject: subject))
    }
}
