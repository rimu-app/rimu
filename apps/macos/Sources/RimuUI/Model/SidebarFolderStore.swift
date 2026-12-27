import Foundation

/// Remembers, per account, what the user closed in the sidebar (its Labels /
/// Folders list and the parent labels that hide their children; everything
/// else is open) and the user's own order of labels, in a preference store
/// (`UserDefaults` in the app, memory in tests).
@MainActor
public final class SidebarFolderStore {
    /// The key holding the ids of accounts whose list is closed.
    static let listsKey: String = "sidebar.collapsedFolderLists"
    /// The key holding the closed parent labels: account id (as text) to paths.
    static let labelsKey: String = "sidebar.collapsedLabels"

    /// The key holding the user's own order: account id (as text) to the
    /// path of a parent ("" for the top level) to its labels' titles in order.
    static let orderKey: String = "sidebar.labelOrder"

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

    /// The user's own order of labels per account.
    ///
    /// - Returns: The orders by account; accounts whose labels are all A to Z are absent.
    public func loadOrder() -> [Int64: LabelOrder] {
        guard let stored = preferences.object(forKey: Self.orderKey) as? [String: Any] else {
            return [:]
        }
        var result: [Int64: LabelOrder] = [:]
        for (key, value) in stored {
            guard let id = Int64(key), let levels = value as? [String: Any] else {
                continue
            }
            let order: LabelOrder = LabelOrder(levels: levels.compactMapValues { $0 as? [String] })
            if !order.isEmpty {
                result[id] = order
            }
        }
        return result
    }

    /// Store the user's own order of labels per account.
    ///
    /// - Parameter orders: The orders by account.
    public func saveOrder(_ orders: [Int64: LabelOrder]) {
        var stored: [String: [String: [String]]] = [:]
        for (id, order) in orders where !order.isEmpty {
            stored[String(id)] = order.levels
        }
        preferences.set(stored, forKey: Self.orderKey)
    }
}
