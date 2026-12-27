import Foundation
import RimuCore

/// One label or folder in the sidebar tree, or a parent that exists only
/// because labels are named under it ("Alarm.com" for "Alarm.com/[Notion]").
public struct LabelNode: Equatable, Identifiable, Sendable {
    /// The full path ("Clients/Acme"), after Gmail's "[Gmail]/" prefix is removed.
    public let path: String
    /// The last part of the path, shown in the row.
    public let title: String
    /// The mailbox, or `nil` for a parent that is not a label of its own.
    public let mailbox: MailboxInfo?
    /// Nesting level: 0 at the top.
    public let depth: Int
    /// The children, in the order they show.
    public let children: [LabelNode]

    /// Identifies the node by its path.
    public var id: String {
        path
    }
}

/// One row of the visible label list.
public struct LabelRow: Equatable, Identifiable, Sendable {
    /// Whether a row has children and whether they show.
    public enum Disclosure: Equatable, Sendable {
        /// No children: no arrow.
        case none
        /// Children hidden: chevron-right.
        case collapsed
        /// Children shown: chevron-down.
        case expanded

        /// Whether the children show.
        public var isExpanded: Bool {
            switch self {
            case .expanded:
                return true
            case .none, .collapsed:
                return false
            }
        }
    }

    /// The account.
    public let accountID: Int64
    /// The node's path (also the key of its open/closed state).
    public let path: String
    /// The title shown.
    public let title: String
    /// The mailbox, or `nil` for a parent that is not a label (it only opens and closes).
    public let mailbox: MailboxInfo?
    /// Nesting level (14 pt of indent per level).
    public let depth: Int
    /// The chevron state.
    public let disclosure: Disclosure
    /// The places it can go to within its level, one step each.
    public let moves: [OrderMove]

    /// Identifies the row by its path.
    public var id: String {
        path
    }

    /// What selecting the row shows: its mailbox, or for a parent that is not
    /// a label of its own, the mail of every label under it.
    public var selection: SidebarSelection {
        guard let mailbox else {
            return .labelGroup(accountID: accountID, path: path)
        }
        return .mailbox(id: mailbox.id)
    }
}

/// Builds the label tree of an account and flattens it into visible rows.
///
/// Names are split on the server's hierarchy delimiter
/// (`MailboxInfo.hierarchyDelimiter`, "/" when the server reports none),
/// and paths are joined with it, so a path is the folder's name as the
/// server writes it, without Gmail's "[Gmail]/" prefix.
public enum LabelTree {
    /// The delimiter used when an account reports none.
    static let defaultDelimiter: Character = "/"

    /// The hierarchy delimiter of an account's folders: the first folder's.
    ///
    /// - Parameter mailboxes: The account's folders or labels.
    /// - Returns: The delimiter; "/" for an account without folders.
    public static func delimiter(of mailboxes: [MailboxInfo]) -> Character {
        mailboxes.first?.hierarchyDelimiter ?? defaultDelimiter
    }

    /// Build the tree from an account's ordinary folders or labels. Each name
    /// (with "[Gmail]/" removed) is split on the delimiter; a missing parent
    /// becomes a node without a mailbox. Siblings are in the order given, by
    /// title where it has none.
    ///
    /// - Parameters:
    ///   - mailboxes: The folders or labels.
    ///   - delimiter: The hierarchy delimiter; `nil` takes the folders' own (`delimiter(of:)`).
    ///   - order: The user's own order of them.
    /// - Returns: The top-level nodes.
    public static func build(
        _ mailboxes: [MailboxInfo], delimiter: Character? = nil, order: LabelOrder = LabelOrder()
    ) -> [LabelNode] {
        let delimiter: Character = delimiter ?? self.delimiter(of: mailboxes)
        let root: Builder = Builder()
        for mailbox in mailboxes {
            let parts: [String] = MailboxOrdering.folderTitle(of: mailbox.name)
                .split(separator: delimiter, omittingEmptySubsequences: true).map(String.init)
            guard !parts.isEmpty else {
                continue
            }
            var node: Builder = root
            for part in parts {
                node = node.child(part)
            }
            node.mailbox = mailbox
        }
        return root.nodes(prefix: nil, depth: 0, delimiter: delimiter, order: order)
    }

    /// The rows to draw: every node except those under a closed one.
    ///
    /// - Parameters:
    ///   - nodes: The top-level nodes.
    ///   - collapsed: Paths of the parents that hide their children.
    ///   - accountID: The account the labels belong to.
    /// - Returns: The rows, top to bottom.
    public static func visibleRows(_ nodes: [LabelNode], collapsed: Set<String>, accountID: Int64) -> [LabelRow] {
        var rows: [LabelRow] = []
        for (index, node) in nodes.enumerated() {
            let disclosure: LabelRow.Disclosure
            if node.children.isEmpty {
                disclosure = .none
            } else {
                disclosure = collapsed.contains(node.path) ? .collapsed : .expanded
            }
            rows.append(
                LabelRow(
                    accountID: accountID, path: node.path, title: node.title, mailbox: node.mailbox, depth: node.depth,
                    disclosure: disclosure, moves: OrderMove.allCases.filter { nodes.indices.contains(index + $0.step) }))
            if disclosure.isExpanded {
                rows.append(contentsOf: visibleRows(node.children, collapsed: collapsed, accountID: accountID))
            }
        }
        return rows
    }

    /// The node at a path.
    ///
    /// - Parameters:
    ///   - path: The path ("Alarm.com/Ops").
    ///   - nodes: The top-level nodes.
    /// - Returns: The node, or `nil` when no label lies at or under that path.
    public static func node(at path: String, in nodes: [LabelNode]) -> LabelNode? {
        for node in nodes {
            if node.path == path {
                return node
            }
            // A deeper path starts with its ancestors' paths; the children say whether it is under this one.
            if path.count > node.path.count, path.hasPrefix(node.path), let found = self.node(at: path, in: node.children) {
                return found
            }
        }
        return nil
    }

    /// The mailboxes of a node and every label under it, at any depth.
    ///
    /// - Parameter node: The node.
    /// - Returns: The mailbox ids, top to bottom.
    public static func mailboxIDs(under node: LabelNode) -> [Int64] {
        (node.mailbox.map { [$0.id] } ?? []) + node.children.flatMap(mailboxIDs(under:))
    }

    /// A mutable trie node used while building.
    private final class Builder {
        /// The mailbox at this path, if it is a label.
        var mailbox: MailboxInfo?
        /// Children by path part.
        var children: [String: Builder] = [:]

        /// The child for a part, created when missing.
        ///
        /// - Parameter part: The path part.
        /// - Returns: The child.
        func child(_ part: String) -> Builder {
            if let existing = children[part] {
                return existing
            }
            let made: Builder = Builder()
            children[part] = made
            return made
        }

        /// The immutable children, in order.
        ///
        /// - Parameters:
        ///   - prefix: The path of this node (`nil` at the root).
        ///   - depth: The depth of the children.
        ///   - delimiter: What joins a path's parts.
        ///   - order: The user's own order.
        /// - Returns: The nodes.
        func nodes(prefix: String?, depth: Int, delimiter: Character, order: LabelOrder) -> [LabelNode] {
            order.sorted(Array(children.keys), under: prefix).compactMap { part in
                guard let child = children[part] else {
                    return nil
                }
                let path: String = prefix.map { "\($0)\(delimiter)\(part)" } ?? part
                return LabelNode(
                    path: path, title: part, mailbox: child.mailbox, depth: depth,
                    children: child.nodes(prefix: path, depth: depth + 1, delimiter: delimiter, order: order))
            }
        }
    }
}
