import Foundation
import RimuCore

extension AppModel {
    /// The search filter bar's chips, derived from the field's text, the
    /// corrections of the shown results and the number of accounts.
    public var filterChips: FilterChipSet {
        FilterChips.chips(text: searchText, corrections: list.searchCorrections, accountCount: sidebar.accounts.count)
    }

    /// A chip's x: a query chip's operator leaves the text; a correction's
    /// word goes back as typed, quoted so it is not corrected again. Either
    /// way the search runs again, as typing does. Grey chips have no x.
    ///
    /// - Parameter chip: The chip.
    public func removeFilterChip(_ chip: FilterChip) {
        switch chip.kind {
        case .query(_, let token, _):
            let edit: SearchEdit = FilterChipEdits.removing(token, from: searchText)
            updateSearch(edit.text, caret: edit.caret)
        case .correction(let typed, _, let token):
            let edit: SearchEdit = FilterChipEdits.replacing(token, with: "\"\(typed)\"", in: searchText)
            updateSearch(edit.text, caret: edit.caret)
        case .suggestion:
            return
        }
    }

    /// A chip's body was clicked.
    ///
    /// A query chip focuses the field and selects its value (which opens the
    /// value list) or, for `has:attachment` and the free-text operators, its
    /// token. A correction puts the corrected word in place of the typed
    /// one. A grey chip appends `has:attachment` (and the search runs), or
    /// appends its bare operator with the caret after it, which opens the
    /// operator's value list.
    ///
    /// - Parameter chip: The chip.
    public func clickFilterChip(_ chip: FilterChip) {
        switch chip.kind {
        case .query:
            guard let range = FilterChipEdits.selection(for: chip) else {
                return
            }
            requestSearchSelection(range)
        case .correction(_, let used, let token):
            let edit: SearchEdit = FilterChipEdits.replacing(token, with: used, in: searchText)
            updateSearch(edit.text, caret: edit.caret)
        case .suggestion(let op):
            switch op {
            case .has:
                let edit: SearchEdit = FilterChipEdits.appending("has:attachment", to: searchText)
                updateSearch(edit.text, caret: edit.caret)
            case .inFolder, .label, .account, .after, .from, .to, .cc, .bcc, .subject, .body, .attachment, .filename, .before,
                .newerThan, .olderThan, .larger, .smaller, .isFlag:
                let edit: SearchEdit = FilterChipEdits.appending(op.name + ":", to: searchText)
                updateSearch(edit.text, caret: edit.caret)
                requestSearchSelection(edit.caret..<edit.caret)
            }
        }
    }

    /// Give the search field the keyboard with a selection (or a caret),
    /// and list the hints for it.
    ///
    /// - Parameter range: The UTF-16 range to select; empty for a caret.
    func requestSearchSelection(_ range: Range<Int>) {
        searchCaret = range.lowerBound
        searchSelectionLength = range.count
        searchCaretRequest = SearchCaretRequest(caret: range.lowerBound, length: range.count, token: (searchCaretRequest?.token ?? 0) + 1)
        refreshSearchHints(textChanged: true, readsCaret: false)
    }
}
