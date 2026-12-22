import Foundation

/// A quick reply box as it was when one of its controls was used. The task
/// of a click may run after Esc closed the box, or after it was opened
/// again: it then no longer belongs to what the user sees.
@MainActor
public struct QuickReplyPress {
    /// The box.
    let quick: QuickReplyModel
    /// Which opening of the box it was.
    private let opening: Int

    /// Take a box as it is now.
    ///
    /// - Parameter quick: The box.
    init(_ quick: QuickReplyModel) {
        self.quick = quick
        opening = quick.closings
    }

    /// Whether the box is open and was not closed since.
    var isCurrent: Bool {
        quick.isOpen && quick.closings == opening
    }
}

/// Where a quick reply was asked for, taken at the click: the task that
/// opens it may run when another conversation or tab is shown.
@MainActor
public struct QuickReplyPlace {
    /// The reader the click was in.
    weak var reader: ReaderModel?
    /// The conversation it showed.
    let threadID: Int64
    /// The box that was open there; once Esc closed it the click is void.
    var box: QuickReplyPress?
}
