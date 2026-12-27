import CoreGraphics
import Foundation

/// A place between two rows of the label list, and the line that shows it.
public struct LabelGap: Equatable, Sendable {
    /// Which edge of a row the line is on.
    public enum Edge: Equatable, Sendable {
        /// Above the row.
        case top
        /// Below it.
        case bottom
    }

    /// The path of the parent it is in; `nil` for the top level.
    public let parent: String?
    /// The title of the label it comes right after; `nil` for the start of the level.
    public let after: String?
    /// The depth of its level, which indents the line.
    public let depth: Int
    /// The path of the row the line is drawn on.
    public let row: String
    /// The edge of that row.
    public let edge: Edge
}

/// Where a dragged label or folder lands when it is dropped now.
public enum LabelDrop: Equatable, Sendable {
    /// Inside the folder at a path; `nil` is the top level (the "Labels" or "Folders" header).
    case into(String?)
    /// Between two rows.
    case between(LabelGap)
}

/// The rows of an account's label list as they are on screen, in the
/// window's coordinates (top-left origin).
struct LabelDropArea {
    /// A label row on screen.
    struct Row {
        /// The row.
        let row: LabelRow
        /// Its frame, starting at its own indent.
        let frame: CGRect
    }

    /// What part of a row the pointer is on.
    enum Zone {
        /// Its top quarter: the place above it.
        case above
        /// Its middle: the row itself.
        case middle
        /// Its bottom quarter: the place below it.
        case below
    }

    /// The rows, top to bottom.
    let rows: [Row]
    /// The "Labels" or "Folders" header.
    let header: CGRect?
    /// The part of the sidebar that scrolls: rows outside it are hidden.
    let visible: CGRect

    /// The row at a height, and the part of it; the 1 pt between two rows
    /// belongs to both, and what lies between the header and the first row to that row.
    ///
    /// - Parameter point: The pointer.
    /// - Returns: The row's index and the part, or `nil` when the pointer is not over the list.
    func hit(at point: CGPoint) -> (index: Int, zone: Zone)? {
        guard visible.contains(point), let first = rows.first else {
            return nil
        }
        let top: CGFloat = header.map { min($0.maxY, first.frame.minY - 1) } ?? first.frame.minY - 1
        guard top <= point.y,
            let index = rows.firstIndex(where: { point.y <= $0.frame.maxY + 1 })
        else {
            return nil
        }
        let frame: CGRect = rows[index].frame
        let edge: CGFloat = frame.height / 4
        if point.y < frame.minY + edge {
            return (index, .above)
        }
        return (index, point.y > frame.maxY - edge ? .below : .middle)
    }
}

/// A label as it is dragged, for `LabelDropPlanner`.
struct DraggedLabel {
    /// Its path.
    let path: String
    /// Whether it can get another parent now: it is a folder of its own, and
    /// the account's folders can be changed.
    let canChangeParent: Bool
    /// What joins the paths' parts.
    let delimiter: Character

    /// The path of its parent; `nil` at the top level.
    var parent: String? {
        SidebarFolderPaths.parent(of: path, delimiter: delimiter)
    }

    /// Whether a row is the label itself or inside it.
    ///
    /// - Parameter row: The row.
    /// - Returns: `true` when it moves along.
    func carries(_ row: LabelRow) -> Bool {
        SidebarFolderPaths.isSelfOrDescendant(row.path, of: path, delimiter: delimiter)
    }
}

/// Finds where a dragged label lands (Figma "Folder levels"): the middle of
/// a row is that label, its top and bottom quarters are the places between
/// rows, and the header is the top level. Pure.
enum LabelDropPlanner {
    /// The indent of a level.
    static let indent: CGFloat = 14
    /// The space before a row's arrow; the line starts there too.
    static let leading: CGFloat = 4

    /// Where a label dropped at a point goes.
    ///
    /// Not offered: the label itself and everything inside it, its parent
    /// (it is there already), the place it has, a parent that is no folder
    /// of its own (but for its own places in it), and while it cannot
    /// change its parent, every other one.
    ///
    /// - Parameters:
    ///   - label: The dragged label.
    ///   - point: The pointer.
    ///   - area: The account's rows on screen.
    /// - Returns: The place, or `nil` when dropping there does nothing.
    static func drop(of label: DraggedLabel, at point: CGPoint, in area: LabelDropArea) -> LabelDrop? {
        if let header = area.header, area.visible.contains(point), header.minY <= point.y, point.y < header.maxY {
            return label.parent == nil || !label.canChangeParent ? nil : .into(nil)
        }
        guard let hit = area.hit(at: point) else {
            return nil
        }
        switch hit.zone {
        case .above:
            return gap(at: hit.index, for: label, pointer: point.x, in: area).map(LabelDrop.between)
        case .below:
            return gap(at: hit.index + 1, for: label, pointer: point.x, in: area).map(LabelDrop.between)
        case .middle:
            let target: LabelRow = area.rows[hit.index].row
            guard label.canChangeParent, target.mailbox != nil, target.path != label.parent, !label.carries(target) else {
                return nil
            }
            return .into(target.path)
        }
    }

    /// The place between two rows. At the end of an open parent several
    /// levels meet there; the pointer's horizontal position picks one.
    ///
    /// - Parameters:
    ///   - index: The index of the row below, or the number of rows for the end of the list.
    ///   - label: The dragged label.
    ///   - pointer: The pointer's horizontal position.
    ///   - area: The account's rows on screen.
    /// - Returns: The place, or `nil` when none is offered or the label has it already.
    private static func gap(at index: Int, for label: DraggedLabel, pointer: CGFloat, in area: LabelDropArea) -> LabelGap? {
        let rows: [LabelRow] = area.rows.map(\.row)
        guard let first = area.rows.first else {
            return nil
        }
        if index > 0, index < rows.count, label.carries(rows[index - 1]), label.carries(rows[index]) {
            // Inside the label itself.
            return nil
        }
        let above: [LabelRow] = rows[..<index].filter { !label.carries($0) }
        let below: LabelRow? = rows[index...].first { !label.carries($0) }
        let deepest: Int = above.last.map { $0.disclosure.isExpanded ? $0.depth + 1 : $0.depth } ?? 0
        let shallowest: Int = min(below?.depth ?? 0, deepest)
        let listEdge: CGFloat = first.frame.minX - CGFloat(first.row.depth) * indent
        let wanted: Int = Int(((pointer - listEdge - leading) / indent).rounded(.down))
        let places: [LabelGap] = (shallowest...deepest).compactMap { depth in
            place(atDepth: depth, below: above, for: label)
                .map { parent, after in
                    LabelGap(
                        parent: parent, after: after, depth: depth, row: rows[max(index - 1, 0)].path,
                        edge: index == 0 ? .top : .bottom)
                }
        }
        guard let gap = places.min(by: { abs($0.depth - wanted) < abs($1.depth - wanted) }),
            gap.parent != label.parent || gap.after != previousSibling(of: label, in: rows)
        else {
            return nil
        }
        return gap
    }

    /// The place at a depth under the rows above it.
    ///
    /// - Parameters:
    ///   - depth: The depth of the level.
    ///   - above: The rows above the place, without the dragged label's.
    ///   - label: The dragged label.
    /// - Returns: The level's parent and the label it comes after; `nil` when the label cannot go to that level.
    private static func place(
        atDepth depth: Int, below above: [LabelRow], for label: DraggedLabel
    ) -> (parent: String?, after: String?)? {
        // Nothing shallower lies between: rows go one level deeper at a time.
        let sibling: LabelRow? = above.last { $0.depth <= depth }.flatMap { $0.depth == depth ? $0 : nil }
        let parentRow: LabelRow? = depth == 0 ? nil : above.last { $0.depth == depth - 1 }
        guard parentRow?.path == label.parent || (label.canChangeParent && (parentRow == nil || parentRow?.mailbox != nil))
        else {
            return nil
        }
        return (parentRow?.path, sibling?.title)
    }

    /// The label a dragged one comes right after now.
    ///
    /// - Parameters:
    ///   - label: The dragged label.
    ///   - rows: The rows.
    /// - Returns: Its title; `nil` when the dragged label is the first of its level.
    private static func previousSibling(of label: DraggedLabel, in rows: [LabelRow]) -> String? {
        guard let index = rows.firstIndex(where: { $0.path == label.path }) else {
            return nil
        }
        let depth: Int = rows[index].depth
        return rows[..<index].last { $0.depth <= depth }.flatMap { $0.depth == depth ? $0.title : nil }
    }
}
