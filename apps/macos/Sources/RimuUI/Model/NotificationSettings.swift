import Foundation
import Observation

/// Where small preferences are kept: `UserDefaults` in the app, memory in tests.
public protocol PreferenceStore: AnyObject {
    /// The value for a key, if set.
    ///
    /// - Parameter key: The key.
    /// - Returns: The stored object.
    func object(forKey key: String) -> Any?

    /// Store a value (or remove it with `nil`).
    ///
    /// - Parameters:
    ///   - value: The value.
    ///   - key: The key.
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: PreferenceStore {}

/// A preference store in memory (the default, so tests never touch the user's defaults).
public final class MemoryPreferences: PreferenceStore {
    /// The values.
    private var values: [String: Any] = [:]

    /// Create an empty store.
    public init() {}

    /// The value for a key.
    ///
    /// - Parameter key: The key.
    /// - Returns: The value, if set.
    public func object(forKey key: String) -> Any? {
        values[key]
    }

    /// Store or remove a value.
    ///
    /// - Parameters:
    ///   - value: The value, or `nil` to remove.
    ///   - key: The key.
    public func set(_ value: Any?, forKey key: String) {
        values[key] = value
    }
}

/// Notification and dock preferences, kept in `UserDefaults` (never in the
/// data directory): notifications on or off per account, message previews,
/// the dock badge, and the last notified message per account (so nothing is
/// notified twice, even after a restart).
@MainActor
@Observable
public final class NotificationSettings {
    /// Whether notifications show the subject and preview (off: "New message from <sender>").
    public var showsPreview: Bool {
        didSet { store.set(showsPreview, forKey: Keys.showsPreview) }
    }
    /// Whether the dock shows the unread count of All inboxes.
    public var showsDockBadge: Bool {
        didSet { store.set(showsDockBadge, forKey: Keys.showsDockBadge) }
    }
    /// Accounts with notifications turned off.
    public private(set) var mutedAccounts: Set<Int64>

    /// The backing store.
    @ObservationIgnored private let store: PreferenceStore

    /// The keys used.
    enum Keys {
        /// Bool.
        static let showsPreview: String = "notifications.showsPreview"
        /// Bool.
        static let showsDockBadge: String = "dock.showsUnreadCount"
        /// [Int64] of muted accounts.
        static let mutedAccounts: String = "notifications.mutedAccounts"
        /// Prefix for the last notified message id per account.
        static let lastNotifiedPrefix: String = "notifications.lastNotified."
    }

    /// Load the settings.
    ///
    /// - Parameter store: Where they are kept (in memory unless the app passes `UserDefaults`).
    public init(store: PreferenceStore = MemoryPreferences()) {
        self.store = store
        self.showsPreview = store.object(forKey: Keys.showsPreview) as? Bool ?? true
        self.showsDockBadge = store.object(forKey: Keys.showsDockBadge) as? Bool ?? true
        let muted: [Int64] = (store.object(forKey: Keys.mutedAccounts) as? [NSNumber])?.map(\.int64Value) ?? []
        self.mutedAccounts = Set(muted)
    }

    /// Whether an account notifies.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: `true` unless turned off.
    public func notifies(_ accountID: Int64) -> Bool {
        !mutedAccounts.contains(accountID)
    }

    /// Turn an account's notifications on or off.
    ///
    /// - Parameters:
    ///   - on: The wanted state.
    ///   - accountID: The account.
    public func setNotifies(_ on: Bool, for accountID: Int64) {
        if on {
            mutedAccounts.remove(accountID)
        } else {
            mutedAccounts.insert(accountID)
        }
        store.set(mutedAccounts.sorted().map { NSNumber(value: $0) }, forKey: Keys.mutedAccounts)
    }

    /// Forget an account's preferences (a removed account): its mute and its mark.
    ///
    /// - Parameter accountID: The account.
    public func forget(_ accountID: Int64) {
        setNotifies(true, for: accountID)
        store.set(nil, forKey: Keys.lastNotifiedPrefix + String(accountID))
    }

    /// The newest message already considered for notifications in an account.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The message id, or `nil` before the first new-mail event.
    public func lastNotified(_ accountID: Int64) -> UInt64? {
        (store.object(forKey: Keys.lastNotifiedPrefix + String(accountID)) as? NSNumber)?.uint64Value
    }

    /// Remember the newest message considered for an account.
    ///
    /// - Parameters:
    ///   - messageID: The message id.
    ///   - accountID: The account.
    public func setLastNotified(_ messageID: UInt64, for accountID: Int64) {
        store.set(NSNumber(value: messageID), forKey: Keys.lastNotifiedPrefix + String(accountID))
    }
}
