import Foundation

/// Where a label stands among the labels of one level.
public struct LabelPlace: Equatable, Sendable {
    /// The titles before it, the nearest first: it goes right after the
    /// first of them that is still there, or to the start of the level.
    public let preceding: [String]
    /// Whether it gives a level that has no order of its own one (the user
    /// chose the place), or leaves such a level A to Z (Undo).
    public let startsOrder: Bool
}

/// The user's own order of an account's labels or folders, by level. A
/// level without one is A to Z; in a level with one, labels it does not
/// name come last, A to Z. Pure.
public struct LabelOrder: Equatable, Sendable {
    /// The key of the top level in `levels`; no label's path is empty.
    private static let topKey: String = ""

    /// The titles in order, by the path of their parent ("" for the top level).
    private(set) var levels: [String: [String]]

    /// Create an order.
    ///
    /// - Parameter levels: The titles in order, by the path of their parent
    ///   ("" for the top level); empty levels are left out.
    public init(levels: [String: [String]] = [:]) {
        self.levels = levels.filter { !$0.value.isEmpty }
    }

    /// Whether every level is A to Z.
    public var isEmpty: Bool {
        levels.isEmpty
    }

    /// Whether a level has an order of its own.
    ///
    /// - Parameter parent: The path of the labels' parent; `nil` for the top level.
    /// - Returns: `false` when it is A to Z.
    func isOwn(under parent: String?) -> Bool {
        levels[parent ?? Self.topKey] != nil
    }

    /// Titles A to Z, as a level without an order of its own shows them.
    ///
    /// - Parameter titles: The titles.
    /// - Returns: Them, sorted without case.
    static func alphabetical(_ titles: [String]) -> [String] {
        titles.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The labels of a level in the order they show.
    ///
    /// - Parameters:
    ///   - titles: Their titles.
    ///   - parent: The path of their parent; `nil` for the top level.
    /// - Returns: The titles: the level's own order, then the ones it does not name, A to Z.
    func sorted(_ titles: [String], under parent: String?) -> [String] {
        let sorted: [String] = Self.alphabetical(titles)
        guard let own = levels[parent ?? Self.topKey] else {
            return sorted
        }
        let listed: Set<String> = Set(titles)
        let named: Set<String> = Set(own)
        return own.filter(listed.contains) + sorted.filter { !named.contains($0) }
    }

    /// Give a level an order.
    ///
    /// - Parameters:
    ///   - titles: Its titles in order; none makes it A to Z.
    ///   - parent: The path of their parent; `nil` for the top level.
    mutating func set(_ titles: [String], under parent: String?) {
        levels[parent ?? Self.topKey] = titles.isEmpty ? nil : titles
    }

    /// Put a label at a place of a level. A level that is A to Z stays so
    /// when that is where the label stands anyway, or when the place does
    /// not start an order.
    ///
    /// - Parameters:
    ///   - title: The label's title.
    ///   - place: Its place.
    ///   - parent: The path of its parent; `nil` for the top level.
    ///   - titles: The level's labels as they show now, with or without it.
    mutating func put(_ title: String, at place: LabelPlace, under parent: String?, among titles: [String]) {
        var ordered: [String] = titles.filter { $0 != title }
        let before: Int? = place.preceding.lazy.compactMap { ordered.firstIndex(of: $0) }.first
        ordered.insert(title, at: before.map { $0 + 1 } ?? 0)
        if !isOwn(under: parent), !place.startsOrder || ordered == Self.alphabetical(ordered) {
            return
        }
        set(ordered, under: parent)
    }

    /// Make room for a label that got another path, before the sidebar
    /// lists it there: the levels under it are kept under the new path too,
    /// and a new title in the same level stands after the old one. What was
    /// kept for the old path stays until `forget`.
    ///
    /// - Parameters:
    ///   - oldPath: Its path before.
    ///   - newPath: Its path after.
    ///   - delimiter: What joins the paths' parts.
    mutating func follow(from oldPath: String, to newPath: String, delimiter: Character) {
        guard oldPath != newPath else {
            return
        }
        for (path, titles) in levels
        where path != Self.topKey && SidebarFolderPaths.isSelfOrDescendant(path, of: oldPath, delimiter: delimiter) {
            levels[SidebarFolderPaths.moved(path, from: oldPath, to: newPath, delimiter: delimiter)] = titles
        }
        let parent: String? = SidebarFolderPaths.parent(of: newPath, delimiter: delimiter)
        guard parent == SidebarFolderPaths.parent(of: oldPath, delimiter: delimiter),
            var titles = levels[parent ?? Self.topKey],
            let index = titles.firstIndex(of: MailboxOrdering.leafName(of: oldPath, delimiter: delimiter))
        else {
            return
        }
        let title: String = MailboxOrdering.leafName(of: newPath, delimiter: delimiter)
        titles.removeAll { $0 == title }
        titles.insert(title, at: min(index + 1, titles.count))
        levels[parent ?? Self.topKey] = titles
    }

    /// Forget a label that is no longer at a path, and the levels under it.
    ///
    /// - Parameters:
    ///   - path: The path.
    ///   - delimiter: What joins its parts.
    mutating func forget(_ path: String, delimiter: Character) {
        levels = levels.filter {
            $0.key == Self.topKey || !SidebarFolderPaths.isSelfOrDescendant($0.key, of: path, delimiter: delimiter)
        }
        let parent: String? = SidebarFolderPaths.parent(of: path, delimiter: delimiter)
        let title: String = MailboxOrdering.leafName(of: path, delimiter: delimiter)
        if let titles = levels[parent ?? Self.topKey] {
            set(titles.filter { $0 != title }, under: parent)
        }
    }

    /// Keep only what an account still lists.
    ///
    /// - Parameter tree: The account's labels.
    /// - Returns: The order without other titles and levels.
    func pruned(to tree: [LabelNode]) -> LabelOrder {
        var kept: [String: [String]] = [:]
        for (path, titles) in levels {
            let nodes: [LabelNode] = path == Self.topKey ? tree : LabelTree.node(at: path, in: tree)?.children ?? []
            let listed: Set<String> = Set(nodes.map(\.title))
            kept[path] = titles.filter(listed.contains)
        }
        return LabelOrder(levels: kept)
    }

    /// Bring back an earlier order where no level got a new one since.
    ///
    /// - Parameter earlier: The earlier order.
    /// - Returns: Both; a level that both have keeps its order here.
    func restoring(_ earlier: LabelOrder) -> LabelOrder {
        LabelOrder(levels: levels.merging(earlier.levels) { now, _ in now })
    }
}
