import Foundation

/// Snapshot hook for account shapes, applied before the first picture:
/// `RIMU_SNAPSHOT_ACCOUNT_SHAPES=circle.blue,-,triangle.coral` shows those
/// shapes in place of the icons of the accounts in sidebar order (`-`, or
/// anything that is not a shape, keeps the icon). They are kept in memory
/// only: for the rest of the run no choice of icon or shape is written to
/// the preferences.
@MainActor
enum AccountShapeSnapshotSample {
    /// Show the shapes the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - store: Every account's icon or shape, with its accounts known.
    static func apply(environment: [String: String], to store: AccountIconStore = .shared) {
        guard let list = environment["RIMU_SNAPSHOT_ACCOUNT_SHAPES"] else {
            return
        }
        let accounts: [Int64] = store.order
        var icons: [String: String] = [:]
        for (account, icon) in store.icons {
            icons[String(account)] = icon.rawValue
        }
        var shapes: [String: String] = [:]
        for (account, name) in zip(accounts, list.split(separator: ",", omittingEmptySubsequences: false)) {
            shapes[String(account)] = String(name)
        }
        let preferences: MemoryPreferences = MemoryPreferences()
        preferences.set(icons, forKey: AccountIconStore.key)
        preferences.set(shapes, forKey: AccountIconStore.shapesKey)
        store.use(preferences: preferences)
        store.sync(accounts: accounts)
    }
}
