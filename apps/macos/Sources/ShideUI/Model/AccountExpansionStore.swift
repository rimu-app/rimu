import Foundation

/// Remembers which accounts are expanded in the sidebar, in a preference
/// store (`UserDefaults` in the app, memory in tests). Accounts start collapsed.
@MainActor
public final class AccountExpansionStore {
    /// The preference key holding the expanded account ids.
    static let key: String = "sidebar.expandedAccounts"

    /// Where the ids are kept.
    private let preferences: PreferenceStore

    /// Create a store.
    ///
    /// - Parameter preferences: Where the expanded ids are kept.
    public init(preferences: PreferenceStore) {
        self.preferences = preferences
    }

    /// The ids of the expanded accounts.
    ///
    /// Numbers are what `save` writes; strings are accepted too, as the
    /// command-line argument domain (`-sidebar.expandedAccounts '(1,2)'`) gives them.
    ///
    /// - Returns: The stored ids; empty when nothing was stored or the value is unreadable.
    public func load() -> Set<Int64> {
        guard let values = preferences.object(forKey: Self.key) as? [Any] else {
            return []
        }
        return Set(values.compactMap { value in
            if let number = value as? NSNumber {
                return number.int64Value
            }
            return (value as? String).flatMap { Int64($0) }
        })
    }

    /// Store the ids of the expanded accounts.
    ///
    /// - Parameter ids: The expanded accounts.
    public func save(_ ids: Set<Int64>) {
        preferences.set(ids.sorted().map { NSNumber(value: $0) }, forKey: Self.key)
    }
}
