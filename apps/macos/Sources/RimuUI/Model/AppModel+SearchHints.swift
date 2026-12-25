import Foundation
import RimuCore

/// A caret position (or a selection) the search field should take, with a
/// token so the same position can be asked for twice.
public struct SearchCaretRequest: Equatable, Sendable {
    /// The caret, a UTF-16 offset; the selection's start when `length` > 0.
    public let caret: Int
    /// The selection's length in UTF-16 units; 0 for a plain caret.
    public let length: Int
    /// Bumped with every request.
    public let token: Int

    /// Make a request.
    ///
    /// - Parameters:
    ///   - caret: The caret or the selection's start, a UTF-16 offset.
    ///   - length: The selection's length (0: a caret).
    ///   - token: Bumped with every request.
    public init(caret: Int, length: Int = 0, token: Int) {
        self.caret = caret
        self.length = length
        self.token = token
    }
}

/// The open Sort menu: which row the pointer or the arrows highlight.
public struct SortMenuState: Equatable, Sendable {
    /// The highlighted row (bg/hover).
    public var highlighted: SearchResultsSort
}

extension AppModel {
    // MARK: Hint panel

    /// Whether the hint panel is on screen: the field has the keyboard and
    /// the text at the caret has a list that Esc did not close.
    public var showsSearchHints: Bool {
        searchFieldFocused && searchHints.isOpen
    }

    /// The search field gained or lost the keyboard: gaining it shows the
    /// hints for the text at the caret (also after Esc closed them).
    ///
    /// - Parameter focused: Whether the field has the keyboard.
    public func searchFocusChanged(_ focused: Bool) {
        guard focused != searchFieldFocused else {
            return
        }
        searchFieldFocused = focused
        if focused {
            refreshSearchHints(textChanged: true)
        }
    }

    /// The caret or the selection moved in the search field (arrows, a
    /// click, typing, a filter chip's click).
    ///
    /// - Parameters:
    ///   - caret: The new caret (the selection's start), a UTF-16 offset.
    ///   - length: The selection's length (0: a caret).
    public func searchCaretMoved(to caret: Int, length: Int = 0) {
        guard caret != searchCaret || length != searchSelectionLength else {
            return
        }
        searchCaret = caret
        searchSelectionLength = length
        refreshSearchHints(textChanged: false)
    }

    /// Recompute the panel's list for the text at the caret; looks people up
    /// (as recipient autocomplete does) for a `from:`/`to:`/`cc:`/`bcc:` value.
    ///
    /// - Parameters:
    ///   - textChanged: Whether the text itself changed (reopens a panel Esc closed).
    ///   - readsCaret: Whether to take the caret from the field editor first.
    func refreshSearchHints(textChanged: Bool, readsCaret: Bool = true) {
        if readsCaret, let live = searchCaretReader?() {
            searchCaret = live
        }
        let caret: Int = min(searchCaret, searchText.utf16.count)
        let context: SearchHintContext = SearchHints.context(text: searchText, caret: caret, selectionLength: searchSelectionLength)
        lookUpPeople(for: context)
        let list: SearchHintList? = SearchHints.list(
            for: context, sources: searchHintSources, now: Date(), calendar: Calendar.current, text: searchText)
        searchHints.update(list, textChanged: textChanged)
    }

    /// The mailboxes, accounts and suggested people the value lists draw from.
    var searchHintSources: SearchHintSources {
        let mailboxes: [SearchHintSources.Mailbox] = sidebar.sections.flatMap { section in
            section.mailboxes.map { SearchHintSources.Mailbox(name: $0.name, accountEmail: section.account.email) }
        }
        return SearchHintSources(mailboxes: mailboxes, accountEmails: sidebar.accounts.map(\.email), people: hintPeople)
    }

    /// Fetch people for a people operator's value (80 ms after typing, off
    /// the main thread), then refresh the panel.
    ///
    /// - Parameter context: The context at the caret.
    private func lookUpPeople(for context: SearchHintContext) {
        let partial: String?
        switch context {
        case .value(let name, let value) where FilterOperator.named(name)?.takesPerson == true && !value.isEmpty:
            partial = value
        case .none, .operators, .groupStart, .value:
            partial = nil
        }
        guard partial != hintPeopleQuery else {
            return
        }
        hintPeopleQuery = partial
        hintPeople = []
        hintPeopleTask?.cancel()
        guard let partial else {
            return
        }
        let service: MailService = self.service
        let limit: UInt32 = RecipientSuggester.limit
        hintPeopleTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(80))
            } catch {
                return
            }
            let people: [Person] = (try? await Background.run {
                try service.suggestRecipients(typed: partial, limit: limit)
            }) ?? []
            guard let self, self.hintPeopleQuery == partial else {
                return
            }
            self.hintPeople = people
            self.refreshSearchHints(textChanged: false)
        }
    }

    /// A key pressed while the search field is edited.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true` when the panel (or Enter's search) used it; `false`
    ///   lets the field and the window handle it as before (Arrow Down to the
    ///   results, Esc clearing the search).
    public func handleSearchKey(_ key: SearchHintPanel.Key) -> Bool {
        switch searchHints.handle(key) {
        case .passThrough:
            return false
        case .handled:
            return true
        case .choose(let index):
            chooseSearchHint(index)
            return true
        case .runSearch:
            Task { await runSearchNow() }
            return true
        }
    }

    /// Choose a row (Enter, Tab or a click): insert the operator or complete
    /// the value, move the caret and keep the keyboard in the field.
    ///
    /// - Parameter index: The row.
    public func chooseSearchHint(_ index: Int) {
        guard let list = searchHints.list, list.rows.indices.contains(index) else {
            return
        }
        let caret: Int = min(searchCaret, searchText.utf16.count)
        let edit: SearchEdit = SearchHints.choose(
            list.rows[index], in: searchText, caret: caret,
            context: SearchHints.context(text: searchText, caret: caret, selectionLength: searchSelectionLength))
        updateSearch(edit.text, caret: edit.caret)
        searchCaretRequest = SearchCaretRequest(caret: edit.caret, token: (searchCaretRequest?.token ?? 0) + 1)
    }

    /// Select a row (the pointer moved over it).
    ///
    /// - Parameter index: The row.
    public func selectSearchHint(_ index: Int) {
        searchHints.select(index)
    }

    /// Run the search for the text as typed now, without the debounce (Enter).
    func runSearchNow() async {
        noteChoice(.list)
        cancelTypedQuery()
        await applySearch(searchText)
    }

    // MARK: Sort

    /// Open the Sort menu (the current order highlighted), or close it.
    public func toggleSortMenu() {
        guard sortMenu == nil else {
            closeSortMenu()
            return
        }
        if acceptsClick(inMessageWindow: nil) {
            sortMenu = SortMenuState(highlighted: searchSort)
        }
    }

    /// Close the Sort menu without changing the order.
    public func closeSortMenu() {
        sortMenu = nil
    }

    /// Highlight a row of the Sort menu (pointer or arrows).
    ///
    /// - Parameter sort: The row.
    public func highlightSort(_ sort: SearchResultsSort) {
        sortMenu?.highlighted = sort
    }

    /// Move the Sort menu's highlight up or down, stopping at the ends.
    ///
    /// - Parameter delta: Rows to move; positive goes down.
    public func moveSortHighlight(by delta: Int) {
        guard let current = sortMenu?.highlighted, let index = SearchResultsSort.allCases.firstIndex(of: current) else {
            return
        }
        let target: Int = min(max(index + delta, 0), SearchResultsSort.allCases.count - 1)
        sortMenu?.highlighted = SearchResultsSort.allCases[target]
    }

    /// Choose an order: close the menu and show the results again in it.
    ///
    /// - Parameter sort: The order.
    /// - Returns: The task that reads the results again.
    @discardableResult
    func startSorting(by sort: SearchResultsSort) -> Task<Void, Never> {
        sortMenu = nil
        guard sort != searchSort else {
            return Task {}
        }
        searchSort = sort
        guard case .search(let query, _) = list.source else {
            return Task {}
        }
        noteChoice(.list)
        return startChanging(.list) {
            self.reader.clear()
            await self.listShown(.search(query: query, sort: sort))
        }
    }

    /// Carry out `startSorting`.
    ///
    /// - Parameter sort: The order.
    public func chooseSort(_ sort: SearchResultsSort) async {
        await startSorting(by: sort).value
    }
}
