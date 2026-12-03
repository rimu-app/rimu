import Foundation

/// The open "Mode menu" of a quick reply (Figma 173:22400): the three modes,
/// the current one filled bg/selected, the pointer's or the arrows' row bg/hover.
public struct QuickReplyModeMenu: Equatable, Sendable {
    /// The box's mode when the menu opened.
    public let current: QuickReplyMode
    /// The row the pointer or the arrows highlight.
    public private(set) var highlighted: QuickReplyMode

    /// A menu opened on the current mode.
    ///
    /// - Parameter current: The box's mode.
    public init(current: QuickReplyMode) {
        self.current = current
        self.highlighted = current
    }

    /// Move the highlight up or down, stopping at the ends.
    ///
    /// - Parameter delta: Rows to move; positive goes down.
    public mutating func move(by delta: Int) {
        let modes: [QuickReplyMode] = QuickReplyMode.allCases
        guard let index = modes.firstIndex(of: highlighted) else {
            return
        }
        highlighted = modes[min(max(index + delta, 0), modes.count - 1)]
    }

    /// Highlight the row under the pointer.
    ///
    /// - Parameter mode: The row's mode.
    public mutating func highlight(_ mode: QuickReplyMode) {
        highlighted = mode
    }

    /// A row's fill: the current mode is selected, else the highlighted row hovers.
    public enum RowFill: Equatable, Sendable {
        /// bg/selected.
        case selected
        /// bg/hover.
        case hover
        /// No fill.
        case none
    }

    /// The fill of a row.
    ///
    /// - Parameter mode: The row's mode.
    /// - Returns: Selected for the current mode, hover for the highlighted one, else none.
    public func fill(of mode: QuickReplyMode) -> RowFill {
        if mode == current {
            return .selected
        }
        return mode == highlighted ? .hover : .none
    }
}
