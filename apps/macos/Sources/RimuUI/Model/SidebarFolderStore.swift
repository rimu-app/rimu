import Foundation

/// Remembers, per account, what the user closed in the sidebar: its Labels /
/// Folders list and the parent labels that hide their children, in a
/// preference store (`UserDefaults` in the app, memory in tests). Everything
/// else is open.
@MainActor
public final class SidebarFolderStore {
    /// The key holding the ids of accounts whose list is closed.
    static let listsKey: String = "sidebar.collapsedFolderLists"
    /// The key holding the closed parent labels: account id (as text) to paths.
    static let labelsKey: String = "sidebar.collapsedLabels"

    /// Where the state is kept.
    private let preferences: PreferenceStore

    /// Create a store.
    ///
    /// - Parameter preferences: Where the state is kept.
    public init(preferences: PreferenceStore) {
        self.preferences = preferences
    }

    /// The accounts whose list is closed.
    ///
    /// - Returns: Their ids; empty when nothing is stored.
    public func loadLists() -> Set<Int64> {
        guard let values = preferences.object(forKey: Self.listsKey) as? [Any] else {
            return []
        }
        return Set(values.compactMap { ($0 as? NSNumber)?.int64Value })
    }

    /// Store the accounts whose list is closed.
    ///
    /// - Parameter ids: The accounts.
    public func saveLists(_ ids: Set<Int64>) {
        preferences.set(ids.sorted().map { NSNumber(value: $0) }, forKey: Self.listsKey)
    }

    /// The closed parent labels per account.
    ///
    /// - Returns: Paths by account; accounts without closed parents are absent.
    public func loadLabels() -> [Int64: Set<String>] {
        guard let stored = preferences.object(forKey: Self.labelsKey) as? [String: Any] else {
            return [:]
        }
        var result: [Int64: Set<String>] = [:]
        for (key, value) in stored {
            guard let id = Int64(key), let paths = value as? [String], !paths.isEmpty else {
                continue
            }
            result[id] = Set(paths)
        }
        return result
    }

    /// Store the closed parent labels per account.
    ///
    /// - Parameter labels: Paths by account.
    public func saveLabels(_ labels: [Int64: Set<String>]) {
        var stored: [String: [String]] = [:]
        for (id, paths) in labels where !paths.isEmpty {
            stored[String(id)] = paths.sorted()
        }
        preferences.set(stored, forKey: Self.labelsKey)
    }
}
