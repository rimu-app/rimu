import Foundation

/// The drafts that Remove dialogs named, by account, each as the editor made
/// last for it. An editor holds all of a draft: what it saved, what it has
/// not saved, the account chosen in it. A saved draft has one editor at a
/// time, so the last one has the last version, whether it is open, idle or
/// closed. The editors are held here, so none is lost by closing. So are
/// those of drafts written while the removal runs, which no dialog named.
@MainActor
struct NamedDrafts {
    /// What dialogs named that were not decided against.
    private var asked: [Int64: [ComposeModel]] = [:]
    /// What the answer was about, for each removal that runs.
    private var answered: [Int64: [ComposeModel]] = [:]
    /// What was written for an account while its removal runs, also when it was closed since.
    private var written: [Int64: [ComposeModel]] = [:]

    /// The drafts dialogs named for an account.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: Their editors, also those that have closed.
    func named(for accountID: Int64) -> [ComposeModel] {
        asked[accountID] ?? []
    }

    /// The drafts the answer to a dialog was about, while its removal runs.
    ///
    /// - Parameter accountID: The account being removed.
    /// - Returns: Their editors, also those that have closed.
    func answered(for accountID: Int64) -> [ComposeModel] {
        answered[accountID] ?? []
    }

    /// A dialog names drafts; what an earlier one named stays named.
    ///
    /// - Parameters:
    ///   - editors: Their editors.
    ///   - accountID: The account the dialog asks about.
    mutating func name(_ editors: [ComposeModel], of accountID: Int64) {
        asked[accountID] = Self.union(asked[accountID] ?? [], editors)
    }

    /// A draft is being sent. That is newer than any answer about it: the
    /// removal that runs neither deletes nor moves it. After a failed
    /// removal it is named again.
    ///
    /// - Parameter editor: Its editor.
    mutating func noteSent(_ editor: ComposeModel) {
        answered = answered.mapValues { editors in editors.filter { $0 !== editor } }
    }

    /// The user answered, and the removal starts. What is being sent by then
    /// is not the answer's to decide.
    ///
    ///
    /// - Parameters:
    ///   - ids: The editors of the drafts the answer is about.
    ///   - accountID: The account.
    mutating func answer(_ ids: Set<UUID>, of accountID: Int64) {
        answered[accountID] = named(for: accountID).filter { ids.contains($0.id) && !$0.isBeingSent }
    }

    /// The drafts written for an account since its removal began, or being
    /// written, and not settled yet: nobody was asked about them, unless they
    /// were named before.
    ///
    /// - Parameter accountID: The account being removed.
    /// - Returns: Their editors, also those that have closed.
    func written(for accountID: Int64) -> [ComposeModel] {
        written[accountID] ?? []
    }

    /// A draft is or was written for an account that is being removed: its
    /// saved version may go with the account, so the editor is held.
    ///
    /// - Parameters:
    ///   - editor: The editor.
    ///   - accountID: The account.
    mutating func noteWritten(_ editor: ComposeModel, of accountID: Int64) {
        written[accountID] = Self.union(written[accountID] ?? [], [editor])
    }

    /// Drafts written meanwhile are settled; one that is written again is noted again.
    ///
    /// - Parameters:
    ///   - editors: Their editors.
    ///   - accountID: The account being removed.
    mutating func settled(_ editors: [ComposeModel], of accountID: Int64) {
        written[accountID]?.removeAll { editor in editors.contains { $0 === editor } }
    }

    /// No removal of the account runs any more: what was written meanwhile
    /// is settled, or saved in the account as any draft.
    ///
    /// - Parameter accountID: The account.
    mutating func letGoOfWritten(_ accountID: Int64) {
        written[accountID] = nil
    }

    /// The user decided against removing an account. A removal that runs keeps its drafts.
    ///
    /// - Parameter accountID: The account.
    mutating func forget(_ accountID: Int64) {
        asked[accountID] = nil
    }

    /// A removal is over. After a failure its drafts stay named, for another try.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - isRemoved: Whether it is gone.
    mutating func removalEnded(_ accountID: Int64, isRemoved: Bool) {
        if isRemoved {
            asked[accountID] = nil
        } else {
            name(answered(for: accountID), of: accountID)
        }
        answered[accountID] = nil
    }

    /// A saved draft got a new editor: it stands for the draft from now on.
    ///
    /// - Parameter editor: The new editor.
    mutating func follow(_ editor: ComposeModel) {
        guard let id = editor.savedDraftID else {
            return
        }
        let replacing: ([ComposeModel]) -> [ComposeModel] = { editors in
            Self.union([], editors.map { $0.savedDraftID == id ? editor : $0 })
        }
        asked = asked.mapValues(replacing)
        answered = answered.mapValues(replacing)
        written = written.mapValues(replacing)
    }

    /// Two lists of editors as one.
    ///
    /// - Parameters:
    ///   - first: One list.
    ///   - second: What is added to it.
    /// - Returns: Each editor once.
    private static func union(_ first: [ComposeModel], _ second: [ComposeModel]) -> [ComposeModel] {
        second.reduce(into: first) { all, editor in
            if !all.contains(where: { $0 === editor }) {
                all.append(editor)
            }
        }
    }
}
