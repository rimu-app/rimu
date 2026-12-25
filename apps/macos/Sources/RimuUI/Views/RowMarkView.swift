import RimuCore
import SwiftUI

/// What was done with a row's message: the marks between the disclosure
/// chevron and the paperclip (Figma "Message row" 6:78, Answered and Forwarded).
enum RowMark: Hashable, CaseIterable {
    /// It was answered.
    case answered
    /// It was forwarded.
    case forwarded

    /// How a mark is drawn on a row.
    struct Look: Equatable {
        /// The mark's colour.
        let color: Color
        /// Its line width on the icon grid of 16 pt.
        let lineWidth: CGFloat

        /// The look the Figma variants have: text/tertiary with the icon
        /// set's own line on the current row while it is unread, and
        /// text/secondary with a line of 1.25 at 12 pt on every other row.
        ///
        /// - Parameters:
        ///   - isCurrent: Whether the row is the current one.
        ///   - isFilled: Whether it is drawn on bg/selected.
        ///   - isRead: Whether its mail is read.
        init(isCurrent: Bool, isFilled: Bool, isRead: Bool) {
            let isFaint: Bool = isCurrent && isFilled && !isRead
            color = isFaint ? Palette.textTertiary : Palette.textSecondary
            lineWidth = isFaint ? 1.25 : 1.25 * 16 / 12
        }
    }

    /// The marks a row shows, in their order. For a conversation the core
    /// has set them from its newest received message.
    ///
    /// - Parameter row: The row.
    /// - Returns: The marks; none for mail that was neither answered nor forwarded.
    static func marks(of row: MessageRow) -> [RowMark] {
        allCases.filter { mark in
            switch mark {
            case .answered:
                return row.isAnswered
            case .forwarded:
                return row.isForwarded
            }
        }
    }

    /// The mark's icon.
    var icon: Icon {
        switch self {
        case .answered:
            return .reply
        case .forwarded:
            return .forward
        }
    }

    /// What VoiceOver reads for the mark.
    var label: String {
        switch self {
        case .answered:
            return "Answered"
        case .forwarded:
            return "Forwarded"
        }
    }
}

/// One mark of a message row: a 12 pt icon that grows with the text size.
struct RowMarkView: View {
    /// The mark.
    let mark: RowMark
    /// Its colour and line.
    let look: RowMark.Look

    /// The icon.
    var body: some View {
        IconView(mark.icon, size: Metrics.scaled(12), color: look.color, lineWidth: look.lineWidth)
            .accessibilityLabel(mark.label)
    }
}
