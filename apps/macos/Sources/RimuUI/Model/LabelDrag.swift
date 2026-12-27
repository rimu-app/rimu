import CoreGraphics
import Foundation
import Observation

/// Where a dragged label or folder lands when it is dropped now.
public enum LabelDrop: Equatable, Sendable {
    /// Inside the folder at a path; `nil` is the top level (the "Labels" or "Folders" header).
    case into(String?)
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

    /// The rows, top to bottom.
    let rows: [Row]
    /// The "Labels" or "Folders" header.
    let header: CGRect?
    /// The part of the sidebar that scrolls: rows outside it are hidden.
    let visible: CGRect

    /// The row at a height; the 1 pt between two rows belongs to both, the upper one first.
    ///
    /// - Parameter point: The pointer.
    /// - Returns: The row, or `nil` when the pointer is not over the list.
    func row(at point: CGPoint) -> Row? {
        guard visible.contains(point) else {
            return nil
        }
        return rows.first { $0.frame.minY - 1 <= point.y && point.y <= $0.frame.maxY + 1 }
    }
}

/// Finds where a dragged label lands. Pure.
enum LabelDropPlanner {
    /// Where a label dropped at a point goes.
    ///
    /// Not offered: the label itself and everything inside it, its parent
    /// (it is there already), and a parent that is no folder of its own.
    ///
    /// - Parameters:
    ///   - path: The dragged label's path.
    ///   - point: The pointer.
    ///   - area: The account's rows on screen.
    ///   - delimiter: What joins the paths' parts.
    /// - Returns: The place, or `nil` when dropping there does nothing.
    static func drop(of path: String, at point: CGPoint, in area: LabelDropArea, delimiter: Character) -> LabelDrop? {
        let parent: String? = SidebarFolderPaths.parent(of: path, delimiter: delimiter)
        if let header = area.header, area.visible.contains(point), header.minY <= point.y, point.y < header.maxY {
            return parent == nil ? nil : .into(nil)
        }
        guard let target = area.row(at: point)?.row, target.mailbox != nil, target.path != parent,
            !SidebarFolderPaths.isSelfOrDescendant(target.path, of: path, delimiter: delimiter)
        else {
            return nil
        }
        return .into(target.path)
    }
}

/// The label or folder being dragged in the sidebar: which one, where the
/// pointer is and where it would land.
@MainActor
@Observable
public final class LabelDragModel {
    /// A row being dragged.
    public struct Dragged: Equatable, Sendable {
        /// Its account.
        public let accountID: Int64
        /// Its path; the rows under it go with it.
        public let path: String
        /// Its own name.
        public let title: String
        /// Its icon.
        public let icon: Icon
        /// Its mailbox; `nil` for a parent that is no folder of its own.
        public let mailboxID: Int64?
        /// What joins the parts of its path.
        public let delimiter: Character
    }

    /// The dragged row, while one is dragged.
    public private(set) var dragged: Dragged?
    /// The pointer, in the window's coordinates (top-left origin).
    public private(set) var point: CGPoint = .zero
    /// Where it lands when dropped now.
    public private(set) var drop: LabelDrop?
    /// How long the pointer rests on a closed parent before it opens.
    @ObservationIgnored var openDelay: Duration = .milliseconds(700)
    /// The closed parent the pointer rests on.
    @ObservationIgnored private var restingPath: String?
    /// The wait before it opens.
    @ObservationIgnored private var opening: Task<Void, Never>?

    /// Follow the pointer.
    ///
    /// - Parameters:
    ///   - dragged: The dragged row.
    ///   - point: The pointer.
    ///   - drop: Where it lands when dropped now.
    func follow(_ dragged: Dragged, to point: CGPoint, drop: LabelDrop?) {
        if self.dragged != dragged {
            self.dragged = dragged
        }
        if self.drop != drop {
            self.drop = drop
        }
        self.point = point
    }

    /// Note the closed parent the pointer is on; it opens when the pointer stays.
    ///
    /// - Parameters:
    ///   - path: Its path; `nil` when the pointer is on none.
    ///   - open: Opens it.
    func rest(on path: String?, open: @escaping @MainActor (String) -> Void) {
        guard path != restingPath else {
            return
        }
        opening?.cancel()
        opening = nil
        restingPath = path
        guard let path else {
            return
        }
        let delay: Duration = openDelay
        opening = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.restingPath == path else {
                return
            }
            self.restingPath = nil
            open(path)
        }
    }

    /// The drag is over; nothing is dropped.
    public func cancel() {
        opening?.cancel()
        opening = nil
        restingPath = nil
        if dragged != nil {
            dragged = nil
        }
        if drop != nil {
            drop = nil
        }
    }

    /// Whether a row is the dragged one or lies under it.
    ///
    /// - Parameters:
    ///   - path: The row's path.
    ///   - accountID: Its account.
    /// - Returns: `true` while it goes with the drag.
    func carries(_ path: String, accountID: Int64) -> Bool {
        guard let dragged, dragged.accountID == accountID else {
            return false
        }
        return SidebarFolderPaths.isSelfOrDescendant(path, of: dragged.path, delimiter: dragged.delimiter)
    }

    /// Where the dragged row of an account lands when dropped now.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The place; `nil` while nothing of that account is dragged.
    func drop(in accountID: Int64) -> LabelDrop? {
        dragged?.accountID == accountID ? drop : nil
    }
}
