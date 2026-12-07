import Foundation
import RimuCore

/// The saved searches of the core, as the app uses them (part of `MailService`).
///
/// A saved search is a query plus the order of its results; that pair is
/// what identifies it. Every call blocks on the store; call them off the
/// main thread.
public protocol SavedSearchService: AnyObject, Sendable {
    /// Every saved search in sidebar order (oldest first).
    ///
    /// - Returns: The saved searches.
    /// - Throws: `RimuError` when the store fails.
    func savedSearches() throws -> [SavedSearchInfo]

    /// Save a search under a name; it goes last in the sidebar.
    ///
    /// - Parameters:
    ///   - name: The name; an empty one becomes the query.
    ///   - query: The query as typed.
    ///   - sort: The order of its results.
    /// - Returns: The saved search; the existing one, unchanged, when that query is already saved with that order.
    /// - Throws: `RimuError` for an empty query, or when the store fails.
    func saveSearch(name: String, query: String, sort: SearchSort) throws -> SavedSearchInfo

    /// Give a saved search another name.
    ///
    /// - Parameters:
    ///   - id: The saved search.
    ///   - name: The new name.
    /// - Returns: `false` when the name is empty, which leaves the old one.
    /// - Throws: `RimuError.NotFound` for an unknown id.
    func renameSavedSearch(id: Int64, name: String) throws -> Bool

    /// Remove a saved search.
    ///
    /// - Parameter id: The saved search.
    /// - Returns: What was removed, for `restoreSavedSearch(removed:)`; `nil` when there was none.
    /// - Throws: `RimuError` when the store fails.
    func removeSavedSearch(id: Int64) throws -> SavedSearchInfo?

    /// Put a removed saved search back in its place (undo).
    ///
    /// - Parameter removed: What `removeSavedSearch(id:)` returned.
    /// - Returns: `false` when the same search was saved again meanwhile, so it stays removed.
    /// - Throws: `RimuError` when the store fails.
    func restoreSavedSearch(removed: SavedSearchInfo) throws -> Bool
}
