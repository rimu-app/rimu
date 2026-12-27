import Foundation
import RimuCore

/// The user's own order of labels and folders (Figma "Folder levels"): kept
/// per account and level on this Mac, followed across renames and moves.
extension SidebarModel {
    /// An account's labels or folders as a tree, in the order they show.
    ///
    /// - Parameter section: The account.
    /// - Returns: The top-level nodes.
    func labelTree(_ section: AccountSection) -> [LabelNode] {
        LabelTree.build(section.folders, order: order(of: section.id))
    }

    /// The order of an account's labels.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The order; empty when every level is A to Z.
    func order(of accountID: Int64) -> LabelOrder {
        labelOrder[accountID] ?? LabelOrder()
    }

    /// The titles of a level as they show.
    ///
    /// - Parameters:
    ///   - parent: The path of the labels' parent; `nil` for the top level.
    ///   - accountID: The account.
    /// - Returns: The titles, top to bottom; empty for an unknown level.
    func labelTitles(under parent: String?, account accountID: Int64) -> [String] {
        guard let section = sections.first(where: { $0.id == accountID }) else {
            return []
        }
        let tree: [LabelNode] = labelTree(section)
        guard let parent else {
            return tree.map(\.title)
        }
        return LabelTree.node(at: parent, in: tree)?.children.map(\.title) ?? []
    }

    /// The place right after a label of a level, or its start.
    ///
    /// - Parameters:
    ///   - title: The label it follows; `nil` for the start of the level.
    ///   - moving: The label that goes there, which is not counted.
    ///   - parent: The path of the level's parent; `nil` for the top level.
    ///   - accountID: The account.
    /// - Returns: The place; it starts an order of the level's own.
    func labelPlace(after title: String?, moving: String?, under parent: String?, account accountID: Int64) -> LabelPlace {
        let titles: [String] = labelTitles(under: parent, account: accountID).filter { $0 != moving }
        guard let title, let index = titles.firstIndex(of: title) else {
            return LabelPlace(preceding: [], startsOrder: true)
        }
        return LabelPlace(preceding: titles[...index].reversed(), startsOrder: true)
    }

    /// Put a label at another place of its level and remember it.
    ///
    /// - Parameters:
    ///   - title: The label's title.
    ///   - place: Its place.
    ///   - parent: The path of its parent; `nil` for the top level.
    ///   - accountID: The account.
    func putLabel(_ title: String, at place: LabelPlace, under parent: String?, account accountID: Int64) {
        var order: LabelOrder = order(of: accountID)
        order.put(title, at: place, under: parent, among: labelTitles(under: parent, account: accountID))
        setLabelOrder(order, account: accountID)
    }

    /// Let the order follow a renamed or moved label, before a load lists it
    /// under its new path (`LabelOrder.follow`); `settleLabelOrder` ends it.
    ///
    /// - Parameters:
    ///   - oldPath: Its path before.
    ///   - newPath: Its path after.
    ///   - place: Its place in the new level; `nil` leaves it to the level's order.
    ///   - accountID: The account.
    ///   - delimiter: What joins the paths' parts.
    func followLabelOrder(
        from oldPath: String, to newPath: String, at place: LabelPlace?, account accountID: Int64, delimiter: Character
    ) {
        var order: LabelOrder = order(of: accountID)
        order.follow(from: oldPath, to: newPath, delimiter: delimiter)
        if let place {
            let parent: String? = SidebarFolderPaths.parent(of: newPath, delimiter: delimiter)
            order.put(
                MailboxOrdering.leafName(of: newPath, delimiter: delimiter), at: place, under: parent,
                among: labelTitles(under: parent, account: accountID))
        }
        setLabelOrder(order, account: accountID)
    }

    /// Forget what the order kept for a path once a load no longer lists it.
    ///
    /// - Parameters:
    ///   - path: The path a label had before it was renamed or moved.
    ///   - accountID: The account.
    ///   - delimiter: What joins its parts.
    func settleLabelOrder(leaving path: String, account accountID: Int64, delimiter: Character) {
        guard let section = sections.first(where: { $0.id == accountID }), LabelTree.node(at: path, in: labelTree(section)) == nil
        else {
            return
        }
        var order: LabelOrder = order(of: accountID)
        order.forget(path, delimiter: delimiter)
        setLabelOrder(order, account: accountID)
    }

    /// Forget a level's own order when it is A to Z anyway: the label whose
    /// place started it has left.
    ///
    /// - Parameters:
    ///   - parent: The path of the level's parent; `nil` for the top level.
    ///   - accountID: The account.
    func dropAlphabeticalOrder(under parent: String?, account accountID: Int64) {
        let titles: [String] = labelTitles(under: parent, account: accountID)
        guard titles == LabelOrder.alphabetical(titles) else {
            return
        }
        var order: LabelOrder = order(of: accountID)
        order.set([], under: parent)
        setLabelOrder(order, account: accountID)
    }
}
