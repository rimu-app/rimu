import CoreGraphics
import RimuCore

/// Development aid for photographing saved searches
/// (`RIMU_SNAPSHOT_SAVED_SEARCH=<state>`, with the query to search in
/// `RIMU_SNAPSHOT_SAVED_QUERY`, "invoice" unless given). Everything is in
/// memory only: the stored saved searches are neither read nor changed.
///
/// States, after the Figma frames of "23 · Saved searches":
/// `save` (three saved searches, results of a search that is not saved, so
/// the filter bar offers "Save search"), `naming` (its new row open for a
/// name), `opened` (a fourth saved search that is the one on screen), `menu`
/// (the first row's right-click menu), `renaming` (the first row's name
/// field) and `removed` (the first row gone, with the undo toast).
@MainActor
enum SavedSearchSnapshotSample {
    /// The states that can be shown.
    enum State: String, CaseIterable {
        /// "Save search" in the filter bar.
        case save
        /// The new row's name field.
        case naming
        /// The saved search on screen, selected.
        case opened
        /// The right-click menu on the first row.
        case menu
        /// The first row's name field.
        case renaming
        /// The undo toast after removing the first row.
        case removed
    }

    /// The sample saved searches of the design.
    private static let samples: [SavedSearchInfo] = [
        SavedSearchInfo(id: -1, name: "Invoices", query: "invoice has:attachment", sort: .relevance, position: 1),
        SavedSearchInfo(id: -2, name: "From Anna", query: "from:anna", sort: .newestFirst, position: 2),
        SavedSearchInfo(id: -3, name: "Needs reply", query: "is:unread in:inbox", sort: .newestFirst, position: 3),
    ]

    /// Show a state in the main window.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let state = environment["RIMU_SNAPSHOT_SAVED_SEARCH"].flatMap(State.init(rawValue:)) else {
            return
        }
        let query: String = environment["RIMU_SNAPSHOT_SAVED_QUERY"] ?? "invoice"
        model.savedSearches.items = samples
        model.updateSearch(query)
        await model.searchTask?.value
        let own: SavedSearchInfo = SavedSearchInfo(
            id: -4, name: "Anna invoices", query: query, sort: .relevance, position: 4)
        switch state {
        case .save:
            break
        case .naming:
            model.beginSavingSearch()
        case .opened:
            model.savedSearches.items = samples + [own]
        case .menu:
            model.savedSearches.items = samples + [own]
            model.openSavedSearchMenu(samples[0].id, at: firstRowPoint(accounts: model.sidebar.sections.count))
            model.highlightRowMenu(0)
        case .renaming:
            model.savedSearches.items = samples + [own]
            model.renameSavedSearch(samples[0].id)
        case .removed:
            model.savedSearches.items = Array(samples.dropFirst()) + [own]
            model.undo.present(
                UndoOffer(kind: .savedSearchRemoved(samples[0]), label: SavedSearchText.removed(samples[0].name)))
        }
    }

    /// A point inside the first saved search's row, as the design's click
    /// (64 from the row's left edge, 18 down), with the sidebar at its
    /// design width, every account collapsed and no Outbox row.
    ///
    /// - Parameter accounts: How many accounts the sidebar lists.
    /// - Returns: The point in the window's coordinates (top-left origin).
    private static func firstRowPoint(accounts: Int) -> CGPoint {
        // Title row, seven mailboxes 1 apart, then a header and the account rows.
        var top: CGFloat = 52 + 1 + (7 * 28 + 6) + 1
        if accounts > 0 {
            top += 32 + 1 + CGFloat(accounts * 28 + (accounts - 1)) + 1
        }
        // The Saved searches header.
        top += 32 + 1
        return CGPoint(x: 8 + 64, y: top + 18)
    }
}
