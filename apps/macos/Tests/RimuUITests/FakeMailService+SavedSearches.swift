import Foundation
import RimuCore
import RimuUI

/// The saved searches of the in-memory `MailService`, kept as the core
/// keeps them: one per query and order, new ones last, a removed one back
/// in its place.
final class FakeSavedSearchStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The stored saved searches.
    private var stored: [SavedSearchInfo] = []
    /// The next id.
    private var nextID: Int64 = 1
    /// The error every call throws, if set.
    private var failure: Error?

    /// The saved searches in sidebar order.
    var all: [SavedSearchInfo] {
        lock.withLock { sorted(stored) }
    }

    /// Make every later call throw (or stop doing so).
    ///
    /// - Parameter error: The error, or `nil`.
    func fail(with error: Error?) {
        lock.withLock { failure = error }
    }

    /// Rows by position, then id.
    ///
    /// - Parameter rows: The rows.
    /// - Returns: The rows in sidebar order.
    private func sorted(_ rows: [SavedSearchInfo]) -> [SavedSearchInfo] {
        rows.sorted { $0.position != $1.position ? $0.position < $1.position : $0.id < $1.id }
    }

    /// See `SavedSearchService.savedSearches()`.
    ///
    /// - Returns: The saved searches.
    /// - Throws: The scripted failure.
    func list() throws -> [SavedSearchInfo] {
        try lock.withLock {
            if let failure { throw failure }
            return sorted(stored)
        }
    }

    /// See `SavedSearchService.saveSearch(name:query:sort:)`.
    ///
    /// - Parameters:
    ///   - name: The name.
    ///   - query: The query.
    ///   - sort: The order.
    /// - Returns: The saved search.
    /// - Throws: The scripted failure, or `RimuError.NotFound` for an empty query.
    func save(name: String, query: String, sort: SearchSort) throws -> SavedSearchInfo {
        try lock.withLock {
            if let failure { throw failure }
            let query: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                throw RimuError.NotFound(message: "search to save not found")
            }
            if let existing = stored.first(where: { $0.query == query && $0.sort == sort }) {
                return existing
            }
            let trimmed: String = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let saved: SavedSearchInfo = SavedSearchInfo(
                id: nextID, name: trimmed.isEmpty ? query : trimmed, query: query, sort: sort,
                position: (stored.map(\.position).max() ?? 0) + 1)
            nextID += 1
            stored.append(saved)
            return saved
        }
    }

    /// See `SavedSearchService.renameSavedSearch(id:name:)`.
    ///
    /// - Parameters:
    ///   - id: The saved search.
    ///   - name: The new name.
    /// - Returns: `false` for an empty name.
    /// - Throws: The scripted failure, or `RimuError.NotFound`.
    func rename(id: Int64, name: String) throws -> Bool {
        try lock.withLock {
            if let failure { throw failure }
            guard let index = stored.firstIndex(where: { $0.id == id }) else {
                throw RimuError.NotFound(message: "saved search not found")
            }
            let trimmed: String = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return false
            }
            stored[index].name = trimmed
            return true
        }
    }

    /// See `SavedSearchService.removeSavedSearch(id:)`.
    ///
    /// - Parameter id: The saved search.
    /// - Returns: What was removed.
    /// - Throws: The scripted failure.
    func remove(id: Int64) throws -> SavedSearchInfo? {
        try lock.withLock {
            if let failure { throw failure }
            guard let index = stored.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            return stored.remove(at: index)
        }
    }

    /// See `SavedSearchService.restoreSavedSearch(removed:)`.
    ///
    /// - Parameter removed: The removed saved search.
    /// - Returns: `false` when its id, or its query and order, are in use again.
    /// - Throws: The scripted failure.
    func restore(_ removed: SavedSearchInfo) throws -> Bool {
        try lock.withLock {
            if let failure { throw failure }
            let taken: Bool = stored.contains {
                $0.id == removed.id || ($0.query == removed.query && $0.sort == removed.sort)
            }
            guard !taken else {
                return false
            }
            stored.append(removed)
            return true
        }
    }
}

/// The saved searches of the fake: each call goes to its `savedSearchStore`.
extension FakeMailService {
    /// See `SavedSearchService.savedSearches()`.
    ///
    /// - Returns: The saved searches.
    func savedSearches() throws -> [SavedSearchInfo] {
        try refuseRead("savedSearches")
        runSavedSearchesHook()
        return try savedSearchStore.list()
    }

    /// See `SavedSearchService.saveSearch(name:query:sort:)`.
    ///
    /// - Returns: The saved search.
    func saveSearch(name: String, query: String, sort: SearchSort) throws -> SavedSearchInfo {
        try savedSearchStore.save(name: name, query: query, sort: sort)
    }

    /// See `SavedSearchService.renameSavedSearch(id:name:)`.
    ///
    /// - Returns: `false` for an empty name.
    func renameSavedSearch(id: Int64, name: String) throws -> Bool {
        try savedSearchStore.rename(id: id, name: name)
    }

    /// See `SavedSearchService.removeSavedSearch(id:)`.
    ///
    /// - Returns: What was removed.
    func removeSavedSearch(id: Int64) throws -> SavedSearchInfo? {
        try savedSearchStore.remove(id: id)
    }

    /// See `SavedSearchService.restoreSavedSearch(removed:)`.
    ///
    /// - Returns: `false` when it could not come back.
    func restoreSavedSearch(removed: SavedSearchInfo) throws -> Bool {
        try savedSearchStore.restore(removed)
    }
}
