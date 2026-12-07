import Foundation
import RimuCore

/// Saved searches: each call forwards to the method of the same name on `Rimu`.
extension RimuMailService {
    /// Forwards to `Rimu.savedSearches()`.
    ///
    /// - Returns: The saved searches in sidebar order.
    public func savedSearches() throws -> [SavedSearchInfo] {
        try core.savedSearches()
    }

    /// Forwards to `Rimu.saveSearch(name:query:sort:)`.
    ///
    /// - Parameters:
    ///   - name: The name; an empty one becomes the query.
    ///   - query: The query as typed.
    ///   - sort: The order of its results.
    /// - Returns: The saved search.
    public func saveSearch(name: String, query: String, sort: SearchSort) throws -> SavedSearchInfo {
        try core.saveSearch(name: name, query: query, sort: sort)
    }

    /// Forwards to `Rimu.renameSavedSearch(id:name:)`.
    ///
    /// - Parameters:
    ///   - id: The saved search.
    ///   - name: The new name.
    /// - Returns: `false` when the name is empty.
    public func renameSavedSearch(id: Int64, name: String) throws -> Bool {
        try core.renameSavedSearch(id: id, name: name)
    }

    /// Forwards to `Rimu.removeSavedSearch(id:)`.
    ///
    /// - Parameter id: The saved search.
    /// - Returns: What was removed, if anything.
    public func removeSavedSearch(id: Int64) throws -> SavedSearchInfo? {
        try core.removeSavedSearch(id: id)
    }

    /// Forwards to `Rimu.restoreSavedSearch(removed:)`.
    ///
    /// - Parameter removed: The removed saved search.
    /// - Returns: `false` when it could not come back.
    public func restoreSavedSearch(removed: SavedSearchInfo) throws -> Bool {
        try core.restoreSavedSearch(removed: removed)
    }
}
