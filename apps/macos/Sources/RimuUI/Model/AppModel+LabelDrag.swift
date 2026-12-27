import CoreGraphics
import Foundation
import RimuCore

/// Dragging a label or folder in the sidebar to where it belongs (Figma
/// "Folder levels"). It stays in its account.
extension AppModel {
    /// Follow the pointer while a label row is dragged: find where it would
    /// land, and open a closed parent the pointer rests on. A row can be
    /// dragged while its account's folders can be changed and nothing is
    /// open over the window.
    ///
    /// - Parameters:
    ///   - row: The dragged row.
    ///   - icon: Its icon.
    ///   - point: The pointer, in the window's coordinates (top-left origin).
    ///   - area: The account's rows on screen.
    func dragLabel(_ row: LabelRow, icon: Icon, to point: CGPoint, in area: LabelDropArea) {
        guard let mailbox = row.mailbox, !isCovered else {
            labelDrag.cancel()
            return
        }
        guard canManageFolders(accountID: row.accountID) else {
            labelDrag.cancel()
            return
        }
        let delimiter: Character = mailbox.hierarchyDelimiter
        labelDrag.follow(
            LabelDragModel.Dragged(
                accountID: row.accountID, path: row.path, title: row.title, icon: icon, mailboxID: mailbox.id,
                delimiter: delimiter),
            to: point, drop: LabelDropPlanner.drop(of: row.path, at: point, in: area, delimiter: delimiter))
        labelDrag.rest(on: closedParent(at: point, in: area)) { [weak self] path in
            guard let self, self.sidebar.isLabelExpanded(path, account: row.accountID) == false else {
                return
            }
            self.sidebar.toggleLabel(path, account: row.accountID)
        }
    }

    /// Drop the dragged label where it would land now.
    ///
    /// - Returns: The move; it does nothing when the label is over no place for it.
    @discardableResult
    func dropLabel() -> Task<Void, Never> {
        guard let dragged = labelDrag.dragged, let drop = labelDrag.drop else {
            labelDrag.cancel()
            return Task {}
        }
        labelDrag.cancel()
        guard let section = sidebar.sections.first(where: { $0.id == dragged.accountID }),
            let mailbox = section.folders.first(where: { $0.id == dragged.mailboxID }),
            MailboxOrdering.folderTitle(of: mailbox.name) == dragged.path
        else {
            return Task {}
        }
        let folder: MovableFolder = MovableFolder(mailbox, in: section)
        switch drop {
        case .into(nil):
            return Task { await moveFolder(folder, into: nil) }
        case .into(.some(let path)):
            guard let parent = section.folders.first(where: { MailboxOrdering.folderTitle(of: $0.name) == path }) else {
                return Task {}
            }
            return Task { await moveFolder(folder, into: parent.id) }
        }
    }

    /// The closed parent under the pointer that a rest opens.
    ///
    /// - Parameters:
    ///   - point: The pointer.
    ///   - area: The account's rows on screen.
    /// - Returns: Its path; `nil` over no row, one without hidden children, or the dragged one.
    private func closedParent(at point: CGPoint, in area: LabelDropArea) -> String? {
        guard let row = area.row(at: point)?.row, !labelDrag.carries(row.path, accountID: row.accountID) else {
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
