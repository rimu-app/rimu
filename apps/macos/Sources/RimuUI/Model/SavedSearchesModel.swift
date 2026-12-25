import Foundation
import Observation
import RimuCore

/// What the sidebar's name field is editing.
public enum SavedSearchEdit: Equatable, Sendable {
    /// A search about to be saved: its row shows last in the section and
    /// nothing is stored until the name is confirmed.
    case new(query: String, sort: SearchResultsSort)
    /// The name of a saved search.
    case rename(id: Int64)
}

/// The wording around saved searches (Figma "23 · Saved searches").
public enum SavedSearchText {
    /// The sidebar section's header.
    public static let header: String = "Saved searches"
    /// The link in the search filter bar.
    public static let save: String = "Save search"

    /// The undo toast after a removal: "Removed Invoices".
    ///
    /// - Parameter name: The saved search's name.
    /// - Returns: The toast text.
    public static func removed(_ name: String) -> String {
        "Removed \(name)"
    }
}

extension SearchResultsSort {
    /// The app's order for one of the core's.
    ///
    /// - Parameter core: The core's order.
    public init(core: SearchSort) {
        switch core {
        case .relevance:
            self = .relevance
        case .newestFirst:
            self = .newestFirst
        case .oldestFirst:
            self = .oldestFirst
        }
    }
}

/// The saved searches in the sidebar (Figma "Saved searches" in the
/// "Sidebar" component) and the name being typed for one.
///
/// A saved search is a query plus the order of its results. The pair
/// identifies it: the same query can be saved once per order, and two saved
/// searches may share a name.
@MainActor
@Observable
public final class SavedSearchesModel {
    /// The saved searches in sidebar order. Settable inside the module for development snapshots.
    public internal(set) var items: [SavedSearchInfo] = []
    /// What the name field is editing, if it is open.
    public private(set) var edit: SavedSearchEdit?
    /// The name field's text.
    public var editText: String = ""
    /// Goes up each time the name field opens, so the view gives it the keyboard.
    public private(set) var editToken: Int = 0

    /// The mail core.
    @ObservationIgnored private let service: SavedSearchService

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: SavedSearchService) {
        self.service = service
    }

    /// Read the saved searches off the main thread; a failure keeps the old list.
    ///
    /// - Returns: Why it could not be read; `nil` when it was.
    @discardableResult
    public func load() async -> Error? {
        let service: SavedSearchService = self.service
        do {
            let loaded: [SavedSearchInfo] = try await Background.run { try service.savedSearches() }
            items = loaded
            return nil
        } catch {
            return error
        }
    }

    /// The saved search of a query and order, if that pair is saved.
    ///
    /// - Parameters:
    ///   - query: The query; surrounding spaces do not count.
    ///   - sort: The order of the results.
    /// - Returns: The saved search, or `nil`.
    public func saved(query: String, sort: SearchResultsSort) -> SavedSearchInfo? {
        let query: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.first { $0.query == query && $0.sort == sort.core }
    }

    /// The row being named for a search that is not saved yet, if any.
    public var newRow: (query: String, sort: SearchResultsSort)? {
        switch edit {
        case .new(let query, let sort):
            return (query, sort)
        case .rename, nil:
            return nil
        }
    }

    /// The saved search being renamed, if any.
    public var renamedID: Int64? {
        switch edit {
        case .rename(let id):
            return id
        case .new, nil:
            return nil
        }
    }

    /// Open the name field for a search to save: the name starts as the query.
    ///
    /// - Parameters:
    ///   - query: The query; an empty one opens nothing.
    ///   - sort: The order of its results.
    public func beginNew(query: String, sort: SearchResultsSort) {
        let query: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return
        }
        edit = .new(query: query, sort: sort)
        editText = query
        editToken += 1
    }

    /// Open the name field on a saved search, holding its name.
    ///
    /// - Parameter id: The saved search; an unknown one opens nothing.
    public func beginRename(_ id: Int64) {
        guard let item = items.first(where: { $0.id == id }) else {
            return
        }
        edit = .rename(id: id)
        editText = item.name
        editToken += 1
    }

    /// Close the name field without saving anything.
    public func cancelEdit() {
        edit = nil
        editText = ""
    }

    /// Confirm the name field and close it: store the new search under the
    /// typed name (an empty name becomes the query), or rename the saved
    /// one (an empty name keeps the old one).
    ///
    /// - Returns: The search that was just saved; `nil` for a rename or a closed field.
    /// - Throws: `RimuError` when the store fails; the field is closed and nothing changed.
    @discardableResult
    public func commitEdit() async throws -> SavedSearchInfo? {
        guard let edit else {
            return nil
        }
        let name: String = editText
        cancelEdit()
        let service: SavedSearchService = self.service
        switch edit {
        case .new(let query, let sort):
            let saved: SavedSearchInfo = try await Background.run {
                try service.saveSearch(name: name, query: query, sort: sort.core)
            }
            await load()
            return saved
        case .rename(let id):
            _ = try await Background.run { try service.renameSavedSearch(id: id, name: name) }
            await load()
            return nil
        }
    }

    /// Remove a saved search.
    ///
    /// - Parameter id: The saved search.
    /// - Returns: What was removed, for `restore(_:)`; `nil` when there was none.
    /// - Throws: `RimuError` when the store fails.
    public func remove(_ id: Int64) async throws -> SavedSearchInfo? {
        if renamedID == id {
            cancelEdit()
        }
        let service: SavedSearchService = self.service
        let removed: SavedSearchInfo? = try await Background.run { try service.removeSavedSearch(id: id) }
        await load()
        return removed
    }

    /// Put a removed saved search back in its place.
    ///
    /// - Parameter removed: What `remove(_:)` returned.
    /// - Returns: `false` when the same search was saved again meanwhile.
    /// - Throws: `RimuError` when the store fails, or the list cannot be read again.
    @discardableResult
    public func restore(_ removed: SavedSearchInfo) async throws -> Bool {
        let service: SavedSearchService = self.service
        let restored: Bool = try await Background.run { try service.restoreSavedSearch(removed: removed) }
        if let error = await load() {
            throw error
        }
        return restored
    }
}
