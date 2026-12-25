import Foundation
import Observation
import RimuCore

/// What a deletion for good is about; decides its wording.
enum DeletionSubject: Equatable, Sendable {
    /// Everything in a Trash.
    case trash
    /// Some messages (search results), at least one.
    case messages(Int)
    /// Some conversations, at least one.
    case conversations(Int)
}

/// The deletion the confirmation asks about. Its plan has the very copies
/// the dialog counted, and only those are deleted.
struct DeletionRequest: Equatable, Identifiable {
    /// Tells this question from another one that looks alike.
    let id: UUID = UUID()
    /// What is deleted.
    let subject: DeletionSubject
    /// The copies.
    let plan: DeletionPlanInfo
    /// The list rows that go; none when a Trash is emptied.
    let rows: [MessageRow]
    /// Where the command was given.
    let place: CommandPlace
    /// The message window it was given in; `nil` for the main window.
    let windowID: UUID?

    /// The dialog's title.
    var title: String {
        DeletionText.title(subject)
    }

    /// The dialog's second line.
    var body: String {
        DeletionText.body(subject, messages: plan.messages)
    }

    /// The label of the button that deletes.
    var confirmTitle: String {
        DeletionText.confirm(subject)
    }
}

/// What a shown Trash holds, for the line over its list.
struct TrashContents: Equatable, Sendable {
    /// The Trash.
    let scope: MailboxScope
    /// How many messages emptying it deletes.
    let messages: UInt32
    /// Their size together.
    let bytes: UInt64
}

/// What the line over the Trash list is counted for: it is counted again
/// when any of this changes.
struct TrashContentsKey: Equatable, Sendable {
    /// The shown Trash; `nil` while another list shows.
    let scope: MailboxScope?
    /// Its messages by the sidebar's count.
    let total: UInt32
    /// Goes up with every change made here (`AppModel.labelRevision`).
    let revision: Int
}

/// Deleting mail for good: the open confirmation and what the shown Trash
/// holds (see `AppModel+Deletion`).
@MainActor
@Observable
final class DeletionModel {
    /// The open confirmations: each window has its own, with its own answer.
    private(set) var requests: [UUID?: DeletionRequest] = [:]
    /// What the shown Trash holds, once counted.
    var contents: TrashContents?

    /// Create it with nothing asked.
    init() {}

    /// Ask in the window the request names. A question that window has
    /// already stays, and this one does not come.
    ///
    /// - Parameter request: The question.
    func ask(_ request: DeletionRequest) {
        if requests[request.windowID] == nil {
            requests[request.windowID] = request
        }
    }

    /// Take a question off its window's screen, unless that shows another one by now.
    ///
    /// - Parameter request: The question.
    /// - Returns: Whether it was there: only then its answer counts.
    @discardableResult
    func end(_ request: DeletionRequest) -> Bool {
        guard requests[request.windowID]?.id == request.id else {
            return false
        }
        requests.removeValue(forKey: request.windowID)
        return true
    }
}
