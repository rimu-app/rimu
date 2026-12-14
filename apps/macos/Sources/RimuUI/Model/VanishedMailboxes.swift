import Foundation
import RimuCore

/// A folder rename the app made itself (`renameMailbox` keeps ids and
/// renames the folders under it too), so the next sidebar reload does not
/// read the new names as other folders that took the old ids.
public struct ExpectedRename: Equatable, Sendable {
    /// The account.
    public let accountID: Int64
    /// The folder's full server name before the rename ("Clients/Acme").
    public let oldName: String
    /// Its full server name after it ("Clients/Acme 2026").
    public let newName: String
    /// What joins the names' parts.
    public let delimiter: Character

    /// The name a mailbox of the account should have after this rename.
    ///
    /// - Parameters:
    ///   - name: The mailbox's full server name before.
    ///   - accountID: The mailbox's account.
    /// - Returns: The name moved under the new one when it was the folder or
    ///   under it; otherwise `name` unchanged.
    func expectedName(of name: String, accountID: Int64) -> String {
        guard accountID == self.accountID else {
            return name
        }
        return SidebarFolderPaths.moved(name, from: oldName, to: newName, delimiter: delimiter)
    }
}

/// A rename the sidebar waits to see (`SidebarModel.expectRename`).
struct PendingRename: Sendable {
    /// The token handed to the caller.
    let id: UUID
    /// The rename.
    var rename: ExpectedRename
    /// The number of store reads begun when the rename finished; `nil`
    /// while the server has not answered.
    var afterRead: Int?
}

/// The mailboxes a sidebar reload no longer lists as they were: gone from
/// the list, or listed with the same id under another account or another
/// name the app did not give it (an id handed to a different folder). The
/// app drops whatever it still holds for them (`AppModel+VanishedFolders`).
public struct VanishedMailboxes: Equatable, Sendable {
    /// Each vanished mailbox with the account that owned it before.
    public private(set) var owners: [Int64: Int64]

    /// Create a set.
    ///
    /// - Parameter owners: Each vanished mailbox id with its former account.
    public init(owners: [Int64: Int64] = [:]) {
        self.owners = owners
    }

    /// The vanished mailbox ids.
    public var ids: Set<Int64> {
        Set(owners.keys)
    }

    /// Whether nothing vanished.
    public var isEmpty: Bool {
        owners.isEmpty
    }

    /// Whether a mailbox vanished.
    ///
    /// - Parameter id: The mailbox.
    /// - Returns: `true` when it is one of them.
    public func contains(_ id: Int64) -> Bool {
        owners[id] != nil
    }

    /// The accounts that lost a mailbox.
    public var accounts: Set<Int64> {
        Set(owners.values)
    }

    /// Add the mailboxes of another set (two reloads before anyone looked).
    ///
    /// - Parameter other: The other set.
    public mutating func formUnion(_ other: VanishedMailboxes) {
        owners.merge(other.owners) { _, newer in newer }
    }

    /// Compare two sidebar contents.
    ///
    /// - Parameters:
    ///   - old: The sections before the reload.
    ///   - new: The sections after it.
    ///   - renames: Renames the app made since `old` was read.
    /// - Returns: The mailboxes of `old` that `new` lacks, or lists under
    ///   another account, or under a name other than the one expected.
    public static func between(
        old: [AccountSection], new: [AccountSection], renames: [ExpectedRename] = []
    ) -> VanishedMailboxes {
        var listed: [Int64: MailboxInfo] = [:]
        for section in new {
            for mailbox in section.mailboxes {
                listed[mailbox.id] = mailbox
            }
        }
        var owners: [Int64: Int64] = [:]
        for section in old {
            for mailbox in section.mailboxes {
                let expected: String = renames.reduce(mailbox.name) { name, rename in
                    rename.expectedName(of: name, accountID: section.id)
                }
                let now: MailboxInfo? = listed[mailbox.id]
                if now?.accountId != mailbox.accountId || now?.name != expected {
                    owners[mailbox.id] = section.id
                }
            }
        }
        return VanishedMailboxes(owners: owners)
    }
}
