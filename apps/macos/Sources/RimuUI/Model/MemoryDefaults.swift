import Foundation
import os

/// A `UserDefaults` that keeps its values in memory only: nothing is read
/// from the user's settings and nothing is written to disk. For a snapshot
/// run, whose views read preferences with `@AppStorage` and so need a real
/// `UserDefaults` (tests use `MemoryPreferences`). Changes are observed as
/// with any other: `@AppStorage` follows them.
final class MemoryDefaults: UserDefaults {
    /// The values, behind a lock: `UserDefaults` may be used from any thread.
    private let values: OSAllocatedUnfairLock<[String: Any]> = OSAllocatedUnfairLock(uncheckedState: [:])

    /// Create an empty store.
    init() {
        // A name that is never written to; only the designated initializer's requirement.
        super.init(suiteName: "app.rimu.memory")!
    }

    /// The value for a key.
    ///
    /// - Parameter defaultName: The key.
    /// - Returns: The value, if set in this run.
    override func object(forKey defaultName: String) -> Any? {
        values.withLockUnchecked { $0[defaultName] }
    }

    /// Store or remove a value and tell the observers of its key.
    ///
    /// - Parameters:
    ///   - value: The value, or `nil` to remove.
    ///   - defaultName: The key.
    override func set(_ value: Any?, forKey defaultName: String) {
        willChangeValue(forKey: defaultName)
        values.withLockUnchecked { $0[defaultName] = value }
        didChangeValue(forKey: defaultName)
    }

    /// Remove a value.
    ///
    /// - Parameter defaultName: The key.
    override func removeObject(forKey defaultName: String) {
        set(nil, forKey: defaultName)
    }
}
