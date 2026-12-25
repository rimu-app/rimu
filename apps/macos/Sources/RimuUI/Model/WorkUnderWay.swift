import Foundation

/// Drafts and waiting messages being read, taken back or queued right now, by
/// account. Each is noted before its first wait: the core may be through with
/// it, and the app not have heard yet, when the account is removed. The
/// removal waits for what is noted before it looks at what is left.
struct WorkUnderWay {
    /// The account of each piece of work; `nil` while it is not known.
    private var accounts: [UUID: Int64?] = [:]

    /// Note work that begins.
    ///
    /// - Parameter accountID: The account it is about; `nil` when that is not known.
    /// - Returns: What ends it (`end`).
    mutating func begin(_ accountID: Int64?) -> UUID {
        let id: UUID = UUID()
        accounts[id] = .some(accountID)
        return id
    }

    /// The work is over, whatever came of it.
    ///
    /// - Parameter id: What `begin` returned.
    mutating func end(_ id: UUID) {
        accounts.removeValue(forKey: id)
    }

    /// Whether work is under way that may be about an account.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: Also `true` for work of which the account is not known.
    func mayConcern(_ accountID: Int64) -> Bool {
        accounts.values.contains { $0 == nil || $0 == accountID }
    }
}
