import CoreGraphics
import Foundation
import Observation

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
        /// Its mailbox; `nil` for a parent that is no folder of its own, which only changes its place in its level.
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
