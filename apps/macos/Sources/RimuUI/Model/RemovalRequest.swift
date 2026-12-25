import Foundation
import RimuCore

/// What the Remove dialog asks: which account goes, the open drafts that go
/// with it, and the account that may keep them instead.
public struct RemovalRequest: Equatable, Sendable {
    /// An open draft of the account.
    public struct Draft: Equatable, Sendable {
        /// Its editor.
        public let id: UUID
        /// Its subject.
        public let subject: String
    }

    /// The account that may keep the drafts.
    public struct Keeper: Equatable, Sendable {
        /// The account.
        public let accountID: Int64
        /// Its name.
        public let name: String
    }

    /// The account to remove.
    public let accountID: Int64
    /// Its open drafts, in the order their editors were opened.
    public var drafts: [Draft] = []
    /// Who may keep them; `nil` without another account.
    public var keeper: Keeper?

    /// "1 open draft: “Q1 roadmap review”." or "2 open drafts: “A”, “B”."; `nil` without one.
    public var draftsText: String? {
        guard !drafts.isEmpty else {
            return nil
        }
        let names: String = drafts.map { UnsavedDraftText.name(subject: $0.subject) }.joined(separator: ", ")
        return "\(drafts.count) open \(drafts.count == 1 ? "draft" : "drafts"): \(names)."
    }

    /// "Keep Draft in Personal" or "Keep Drafts in Personal"; `nil` when
    /// there is nothing to keep or nobody to keep it.
    public var keepTitle: String? {
        guard let keeper, !drafts.isEmpty else {
            return nil
        }
        return "Keep \(drafts.count == 1 ? "Draft" : "Drafts") in \(keeper.name)"
    }

    /// Whether the answer to this question also answers another one: it names every draft of that one.
    ///
    /// - Parameter later: What would be asked now.
    /// - Returns: `false` when a draft would go or move that this question did not name.
    func covers(_ later: RemovalRequest) -> Bool {
        Set(later.drafts.map(\.id)).isSubset(of: drafts.map(\.id))
    }
}

/// What the user chose for the drafts the Remove dialog named (`NamedDrafts`).
enum RemovedDrafts: Equatable, Sendable {
    /// They go with the account.
    case delete
    /// They become drafts of another account.
    case move(to: Int64)
}

/// Nothing was removed: the dialog was cancelled before the removal started,
/// or asks again.
struct RemovalNotConfirmed: Error {}

/// The wording for a draft that is named in a question.
enum UnsavedDraftText {
    /// A draft's subject in quotation marks.
    ///
    /// - Parameter subject: The subject.
    /// - Returns: “Subject”, or "(no subject)" as everywhere else.
    static func name(subject: String) -> String {
        subject.isEmpty ? "(no subject)" : "“\(subject)”"
    }
}
