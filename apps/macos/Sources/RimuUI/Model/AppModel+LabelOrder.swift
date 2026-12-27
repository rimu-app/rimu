import Foundation
import RimuCore

/// The user's own order of labels and folders (Figma "Folder levels"): one
/// step up or down for VoiceOver and the keyboard, and "Sort A to Z" with
/// its Undo. All of it is local, so it works while the account is offline.
extension AppModel {
    /// Move a label one place within its level; at its end, or behind a
    /// question, nothing happens.
    ///
    /// - Parameters:
    ///   - row: The label's row.
    ///   - move: The direction.
    func moveLabel(_ row: LabelRow, by move: OrderMove) {
        guard acceptsClick(in: mainWindow), let section = sidebar.sections.first(where: { $0.id == row.accountID }) else {
            return
        }
        let parent: String? = SidebarFolderPaths.parent(of: row.path, delimiter: LabelTree.delimiter(of: section.folders))
        let titles: [String] = sidebar.labelTitles(under: parent, account: row.accountID)
        guard let index = titles.firstIndex(of: row.title), titles.indices.contains(index + move.step) else {
            return
        }
        let others: [String] = titles.filter { $0 != row.title }
        let place: Int = index + move.step
        sidebar.putLabel(
            row.title, at: LabelPlace(preceding: others[..<place].reversed(), startsOrder: true), under: parent,
            account: row.accountID)
    }

    /// "Sort A to Z": forget the account's own order of labels, and offer to bring it back.
    ///
    /// - Parameter accountID: The account.
    func sortLabels(accountID: Int64) {
        let order: LabelOrder = sidebar.order(of: accountID)
        guard !order.isEmpty, let section = sidebar.sections.first(where: { $0.id == accountID }) else {
            return
        }
        sidebar.setLabelOrder(LabelOrder(), account: accountID)
        undo.present(
            UndoOffer(
                kind: .labelsSorted(accountID: accountID, order: order),
                label: FolderDeleteText.sorted(isLabel: section.account.usesLabels), accountID: accountID))
    }

    /// Undo "Sort A to Z": bring the order back for the labels there still
    /// are; a level that got a new order since keeps that one.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - order: The order it had.
    func undoLabelsSorted(accountID: Int64, order: LabelOrder) {
        guard let section = sidebar.sections.first(where: { $0.id == accountID }) else {
            return
        }
        let restored: LabelOrder = sidebar.order(of: accountID).restoring(order)
        sidebar.setLabelOrder(restored.pruned(to: sidebar.labelTree(section)), account: accountID)
    }
}
