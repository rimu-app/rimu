import CoreGraphics
import Foundation
import RimuCore

/// Saved searches in the main window: saving the search that is open,
/// running one from the sidebar, its right-click menu, renaming and
/// removing with undo (Figma "23 · Saved searches").
extension AppModel {
    // MARK: State

    /// The saved search whose query and order are the ones on screen: its
    /// sidebar row is the selected one. `nil` outside search, and for a
    /// search that is not saved in this order.
    public var activeSavedSearchID: Int64? {
        guard case .search(let query, let sort) = list.source else {
            return nil
        }
        return savedSearches.saved(query: query, sort: sort)?.id
    }

    /// Whether the filter bar offers "Save search": results are shown for a
    /// search that is not saved in this order and is not being named now.
    public var showsSaveSearch: Bool {
        saveSearchUnavailableReason == nil
    }

    /// Why "Save search" cannot run now, or `nil` when it can.
    var saveSearchUnavailableReason: String? {
        guard case .search = list.source else {
            return "Search first"
        }
        if activeSavedSearchID != nil {
            return "Already saved"
        }
        return savedSearches.newRow == nil ? nil : "Name the search first"
    }

    // MARK: Saving

    /// "Save search" (`⌘S`, the filter bar's link, the palette): show the
    /// sidebar and open a new row at the end of its Saved searches, the name
    /// field holding the query. Nothing is stored until the name is confirmed.
    public func beginSavingSearch() {
        guard showsSaveSearch, acceptsClick(inMessageWindow: nil), case .search(let query, let sort) = list.source else {
            return
        }
        rowMenu = nil
        sortMenu = nil
        savedSearches.beginNew(query: query, sort: sort)
        sidebarRevealRequest += 1
    }

    /// Return in the name field (or the field losing the keyboard): keep
    /// the name. A failure shows as a notice and changes nothing.
    public func commitSavedSearchEdit() async {
        guard savedSearches.edit != nil else {
            return
        }
        do {
            try await savedSearches.commitEdit()
        } catch {
            notice = "Could not save the search: \(ErrorText.describe(error))"
        }
        focusRequest = .list
    }

    /// Esc in the name field: close it; a search being saved is not saved.
    public func cancelSavedSearchEdit() {
        guard savedSearches.edit != nil else {
            return
        }
        savedSearches.cancelEdit()
        focusRequest = .list
    }

    // MARK: Opening

    /// A click on a saved search: put its query in the search field and
    /// show its results in its order, in the mailbox tab.
    ///
    /// - Parameter id: The saved search.
    public func openSavedSearch(_ id: Int64) async {
        guard let saved = savedSearches.items.first(where: { $0.id == id }) else {
            return
        }
        noteChoice(.list)
        savedSearches.cancelEdit()
        cancelTypedQuery()
        columns.closeSidebarOverList()
        searchText = saved.query
        searchCaret = saved.query.utf16.count
        searchSelectionLength = 0
        refreshSearchHints(textChanged: true, readsCaret: false)
        searchSort = SearchResultsSort(core: saved.sort)
        sortMenu = nil
        await applySearch(saved.query)
        focusRequest = .list
    }

    // MARK: The menu

    /// A right-click on a saved search: open its menu (Rename, Remove) at
    /// the click. The search is not opened.
    ///
    /// - Parameters:
    ///   - id: The saved search.
    ///   - point: The click, in the window's coordinates (top-left origin).
    public func openSavedSearchMenu(_ id: Int64, at point: CGPoint) {
        guard !palette.isOpen, !tabs.isMenuOpen, movePicker == nil, sortMenu == nil,
            acceptsClick(inMessageWindow: nil), savedSearches.items.contains(where: { $0.id == id })
        else {
            rowMenu = nil
            return
        }
        rowMenu = RowMenuState(target: .savedSearch(id), entries: RowMenu.savedSearch, point: point, highlighted: nil)
    }

    /// "Rename" in the menu: open the name field on the row.
    ///
    /// - Parameter id: The saved search.
    public func renameSavedSearch(_ id: Int64) {
        savedSearches.beginRename(id)
    }

    /// "Remove" in the menu: remove the saved search and offer undo with
    /// the toast "Removed <name>". The results on screen stay. A failure
    /// shows as a notice.
    ///
    /// - Parameter id: The saved search.
    public func removeSavedSearch(_ id: Int64) async {
        do {
            guard let removed = try await savedSearches.remove(id) else {
                return
            }
            undo.present(UndoOffer(kind: .savedSearchRemoved(removed), label: SavedSearchText.removed(removed.name)))
            runningTurn?.arrive()
        } catch {
            notice = "Could not remove the saved search: \(ErrorText.describe(error))"
        }
    }

    /// Undo a removal: the saved search comes back in its place. A failure
    /// shows as a notice.
    ///
    /// - Parameter removed: The removed saved search.
    /// - Returns: Whether it is in the sidebar, also when the same search
    ///   was saved again meanwhile; a notice says why not.
    func restoreSavedSearch(_ removed: SavedSearchInfo) async -> Bool {
        do {
            try await savedSearches.restore(removed)
            return true
        } catch {
            notice = "Could not bring the saved search back: \(ErrorText.describe(error))"
            return false
        }
    }
}
