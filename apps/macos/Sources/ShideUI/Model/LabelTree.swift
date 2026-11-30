import Foundation
import ShideCore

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
    /// The children, sorted by title.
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
        /// No children: no chevron.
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
/// `MailboxInfo` carries no hierarchy delimiter, so names are split on "/".
public enum LabelTree {
    /// The hierarchy delimiter (the bridge does not report the server's).
    static let delimiter: Character = "/"

    /// Build the tree from an account's ordinary folders or labels. Each name
    /// (with "[Gmail]/" removed) is split on "/"; a missing parent becomes a
    /// node without a mailbox. Siblings are sorted by title, case-insensitively.
    ///
    /// - Parameter mailboxes: The folders or labels.
    /// - Returns: The top-level nodes.
    public static func build(_ mailboxes: [MailboxInfo]) -> [LabelNode] {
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
        return root.nodes(prefix: nil, depth: 0)
    }

    /// The rows to draw: every top-level node, and the children of each
    /// expanded node whose ancestors are all expanded too.
    ///
    /// - Parameters:
    ///   - nodes: The top-level nodes.
    ///   - expanded: Paths of the parents that show their children.
    ///   - accountID: The account the labels belong to.
    /// - Returns: The rows, top to bottom.
    public static func visibleRows(_ nodes: [LabelNode], expanded: Set<String>, accountID: Int64) -> [LabelRow] {
        var rows: [LabelRow] = []
        for node in nodes {
            let disclosure: LabelRow.Disclosure
            if node.children.isEmpty {
                disclosure = .none
            } else {
                disclosure = expanded.contains(node.path) ? .expanded : .collapsed
            }
            rows.append(
                LabelRow(
                    accountID: accountID, path: node.path, title: node.title, mailbox: node.mailbox, depth: node.depth,
                    disclosure: disclosure))
            if disclosure.isExpanded {
                rows.append(contentsOf: visibleRows(node.children, expanded: expanded, accountID: accountID))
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
            if path.hasPrefix(node.path + String(delimiter)), let found = self.node(at: path, in: node.children) {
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

        /// The immutable, sorted children.
        ///
        /// - Parameters:
        ///   - prefix: The path of this node (`nil` at the root).
        ///   - depth: The depth of the children.
        /// - Returns: The nodes.
        func nodes(prefix: String?, depth: Int) -> [LabelNode] {
            children.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.compactMap { part in
                guard let child = children[part] else {
                    return nil
                }
                let path: String = prefix.map { "\($0)\(LabelTree.delimiter)\(part)" } ?? part
                return LabelNode(
                    path: path, title: part, mailbox: child.mailbox, depth: depth,
                    children: child.nodes(prefix: path, depth: depth + 1))
            }
        }
    }
}
