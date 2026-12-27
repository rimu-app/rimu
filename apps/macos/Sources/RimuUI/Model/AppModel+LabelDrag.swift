import CoreGraphics
import Foundation
import RimuCore

/// Dragging a label or folder in the sidebar to where it belongs (Figma
/// "Folder levels"): another parent, or another place among its siblings.
/// It stays in its account.
extension AppModel {
    /// Follow the pointer while a label row is dragged: find where it would
    /// land, and open a closed parent the pointer rests on. A row can be
    /// dragged while nothing is open over the window. While its account's
    /// folders can't be changed, and for a parent that is no folder of its
    /// own, only the places within its level are offered: they are local.
    ///
    /// - Parameters:
    ///   - row: The dragged row.
    ///   - icon: Its icon.
    ///   - point: The pointer, in the window's coordinates (top-left origin).
    ///   - area: The account's rows on screen.
    func dragLabel(_ row: LabelRow, icon: Icon, to point: CGPoint, in area: LabelDropArea) {
        guard !isCovered, acceptsClick(in: mainWindow), let section = sidebar.sections.first(where: { $0.id == row.accountID }) else {
            labelDrag.cancel()
            return
        }
        let delimiter: Character = LabelTree.delimiter(of: section.folders)
        let canChangeParent: Bool = row.mailbox != nil && canManageFolders(accountID: row.accountID)
        let label: DraggedLabel = DraggedLabel(path: row.path, canChangeParent: canChangeParent, delimiter: delimiter)
        labelDrag.follow(
            LabelDragModel.Dragged(
                accountID: row.accountID, path: row.path, title: row.title, icon: icon, mailboxID: row.mailbox?.id,
                delimiter: delimiter),
            to: point, drop: LabelDropPlanner.drop(of: label, at: point, in: area))
        labelDrag.rest(on: canChangeParent ? closedParent(at: point, in: area) : nil) { [weak self] path in
            guard let self, self.sidebar.isLabelExpanded(path, account: row.accountID) == false else {
                return
            }
            self.sidebar.toggleLabel(path, account: row.accountID)
        }
    }

    /// Drop the dragged label where it would land now: another place in its
    /// level is remembered at once, another parent is a move on the server.
    /// Behind a question the drag only ends.
    ///
    /// - Returns: The move; it does nothing when the label is over no place
    ///   for it, or only its place changed.
    @discardableResult
    func dropLabel() -> Task<Void, Never> {
        guard let dragged = labelDrag.dragged, let drop = labelDrag.drop, acceptsClick(in: mainWindow) else {
            labelDrag.cancel()
            return Task {}
        }
        labelDrag.cancel()
        switch drop {
        case .into(let parent):
            return moveDragged(dragged, into: parent, at: nil)
        case .between(let gap):
            let place: LabelPlace = sidebar.labelPlace(
                after: gap.after, moving: dragged.title, under: gap.parent, account: dragged.accountID)
            guard gap.parent != SidebarFolderPaths.parent(of: dragged.path, delimiter: dragged.delimiter) else {
                sidebar.putLabel(dragged.title, at: place, under: gap.parent, account: dragged.accountID)
                return Task {}
            }
            return moveDragged(dragged, into: gap.parent, at: place)
        }
    }

    /// Move a dropped label into another parent.
    ///
    /// - Parameters:
    ///   - dragged: The label as it was dragged.
    ///   - parentPath: The path of its new parent; `nil` for the top level.
    ///   - place: Its place there; `nil` leaves it to the level's order.
    /// - Returns: The move; it does nothing when the label or the parent went meanwhile.
    private func moveDragged(
        _ dragged: LabelDragModel.Dragged, into parentPath: String?, at place: LabelPlace?
    ) -> Task<Void, Never> {
        guard let section = sidebar.sections.first(where: { $0.id == dragged.accountID }),
            let mailbox = section.folders.first(where: { $0.id == dragged.mailboxID }),
            MailboxOrdering.folderTitle(of: mailbox.name) == dragged.path
        else {
            return Task {}
        }
        let folder: MovableFolder = MovableFolder(mailbox, in: section)
        guard let parentPath else {
            return Task { await moveFolder(folder, into: nil, at: place) }
        }
        guard let parent = section.folders.first(where: { MailboxOrdering.folderTitle(of: $0.name) == parentPath }) else {
            return Task {}
        }
        return Task { await moveFolder(folder, into: parent.id, at: place) }
    }

    /// The closed parent under the pointer that a rest opens.
    ///
    /// - Parameters:
    ///   - point: The pointer.
    ///   - area: The account's rows on screen.
    /// - Returns: Its path; `nil` over no row, one without hidden children, or the dragged one.
    private func closedParent(at point: CGPoint, in area: LabelDropArea) -> String? {
        guard let hit = area.hit(at: point), hit.zone == .middle else {
            return nil
        }
        let row: LabelRow = area.rows[hit.index].row
        guard !labelDrag.carries(row.path, accountID: row.accountID) else {
            return nil
        }
        switch row.disclosure {
        case .collapsed:
            return row.path
        case .none, .expanded:
            return nil
        }
    }
}
