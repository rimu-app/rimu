import Foundation
import Observation
import RimuCore

/// What the message list shows.
public enum ListSource: Equatable, Sendable {
    /// Nothing (no accounts yet).
    case none
    /// A mailbox, newest first.
    case mailbox(id: Int64)
    /// Several mailboxes together (a parent label's), newest first; each row names its mailbox.
    case mailboxes(ids: [Int64])
    /// The Outbox: its rows come from `OutboxModel`, not from this list.
    case outbox
    /// A unified smart mailbox across accounts, newest first.
    case smart(SmartMailbox)
    /// Search results for a query, in the chosen order (best first by default).
    case search(query: String, sort: SearchResultsSort = .relevance)
}

/// The row under the cursor left the search results (`MessageListModel.settle`).
struct CursorLoss: Sendable {
    /// The row.
    let row: UInt64
    /// The row to go on to; `nil` when there is none.
    let next: UInt64?
}

/// The rows of the message list, loaded in windows, the expanded
/// conversations with their messages, and the selected row.
///
/// Mailboxes and smart mailboxes list conversations (one row per thread,
/// its newest message, `threadCount` messages); a conversation of several
/// messages can expand to one child row per message (see `ThreadedListRows`).
/// Search lists messages.
@MainActor
@Observable
public final class MessageListModel {
    /// The default window size.
    public static let defaultPageSize: UInt32 = 100
    /// Start loading the next window when the user is this close to the end.
    public static let prefetchDistance: Int = 20

    /// What the list shows.
    public private(set) var source: ListSource = .none
    /// The quick filters that are on; always empty outside mailbox lists.
    public private(set) var filters: Set<QuickFilter> = []
    /// The conversations opened under the filters that are on, by thread
    /// id: they stay listed after they stop matching (a read message under
    /// "Unread"), until the filters or the source change.
    public private(set) var keptThreads: Set<Int64> = []
    /// The loaded rows.
    public private(set) var rows: [MessageRow] = []
    /// The selected row: a list row, or a child row of an expanded conversation.
    public private(set) var selection: ListItem?
    /// The conversations selected beyond the cursor row (multiple selection).
    public internal(set) var multi: ListSelection = ListSelection()
    /// The expanded conversations, by thread id (kept across reloads, not saved).
    public private(set) var expandedThreads: Set<Int64> = []
    /// The loaded messages of expanded conversations, by thread id, oldest first.
    public private(set) var childrenByThread: [Int64: [MessageRow]] = [:]
    /// Whether a window is being fetched.
    public private(set) var isLoading: Bool = false
    /// Whether every row has been loaded.
    public private(set) var reachedEnd: Bool = false
    /// Total hits for a search; `nil` for mailboxes.
    public private(set) var searchTotal: UInt64?
    /// Search only: the words the core corrected for these results
    /// (typed, used), in query order; empty otherwise.
    public private(set) var searchCorrections: [SearchCorrection] = []
    /// The words the shown search matched, per place they are highlighted
    /// in; `nil` outside a search.
    public private(set) var searchHighlight: SearchHighlight?
    /// The last load error, shown above the list.
    public private(set) var loadError: String?

    /// Rows per window.
    @ObservationIgnored public let pageSize: UInt32
    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// The window being fetched, while `isLoading`.
    @ObservationIgnored private var pageLoad: Task<PageLoad, Never>?
    /// Bumped whenever the source changes, so late results of an old source are dropped.
    @ObservationIgnored private(set) var generation: Int = 0
    /// Bumped on every local change of the rows (a row removed or changed in
    /// place), so a window read before the change is not shown over it.
    @ObservationIgnored private var edits: Int = 0
    /// Numbers the reloads in the order they start.
    @ObservationIgnored private var reloadsStarted: Int = 0
    /// The number of the latest-started reload whose rows are shown.
    @ObservationIgnored private var shownReload: Int = 0
    /// Search only: the rows moved to another folder since the source was shown.
    @ObservationIgnored private var moves: SearchMoves = SearchMoves()
    /// Search only: the rows of which it is not known yet whether they are
    /// still found; after a read that failed, until one works.
    @ObservationIgnored private var unsettled: Set<UInt64> = []
    /// Search only: the rows marked here (read by being opened, or starred):
    /// under `is:unread` they are not found any more, but stay listed.
    @ObservationIgnored private var marks: SearchMarks = SearchMarks()
    /// The messages shown as read before the core stored it, until it did.
    @ObservationIgnored private var unstoredRead: Set<UInt64> = []
    /// Search only: whether the last reload failed, so that the rows are from before a change.
    @ObservationIgnored private(set) var isOutdated: Bool = false
    /// The question that settles them, while there is one.
    @ObservationIgnored private var settling: Task<CursorLoss?, Never>?

    /// Create a model.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - pageSize: Rows per window.
    public init(service: MailService, pageSize: UInt32 = MessageListModel.defaultPageSize) {
        self.service = service
        self.pageSize = pageSize
    }

    /// The single mailbox the rows are listed from; `nil` for smart mailboxes
    /// and search results (their rows name their own mailbox).
    public var mailboxContext: Int64? {
        switch source {
        case .mailbox(let id):
            return id
        case .mailboxes, .smart, .search, .outbox, .none:
            return nil
        }
    }

    /// Whether rows stand for conversations (mailboxes and smart mailboxes);
    /// search results are single messages.
    public var showsConversations: Bool {
        source.rowScope == .conversation
    }

    /// Whether the list shows search results.
    public var isSearch: Bool {
        switch source {
        case .search:
            return true
        case .mailbox, .mailboxes, .smart, .outbox, .none:
            return false
        }
    }

    /// Whether the rows are in an order that date headers describe. Search
    /// results by relevance are not in date order, so they get no headers;
    /// mailboxes and results by date do.
    public var isInDateOrder: Bool {
        switch source {
        case .search(_, let sort):
            switch sort {
            case .relevance:
                return false
            case .newestFirst, .oldestFirst:
                return true
            }
        case .mailbox, .mailboxes, .smart, .outbox, .none:
            return true
        }
    }

    /// The selected list row (a selected child's conversation row); actions act on it.
    public var selectedID: UInt64? {
        selection?.rowID
    }

    /// The selected child message, when a child row is selected.
    public var selectedChildID: UInt64? {
        switch selection {
        case .child(_, let message):
            return message
        case .conversation, .none:
            return nil
        }
    }

    /// The visible rows: list rows and the children of expanded conversations.
    public var visible: ThreadedListRows {
        ThreadedListRows(rows: rows, conversations: showsConversations, expanded: expandedThreads, children: childrenByThread)
    }

    /// Whether a row shows a disclosure chevron.
    ///
    /// - Parameter row: The list row.
    /// - Returns: `true` for a conversation of more than one message.
    public func hasChildren(_ row: MessageRow) -> Bool {
        ThreadedListRows.hasChildren(row, conversations: showsConversations)
    }

    /// Whether a list row's conversation is expanded.
    ///
    /// - Parameter rowID: The list row.
    /// - Returns: `true` when expanded.
    public func isExpanded(_ rowID: UInt64) -> Bool {
        guard let row = rows.first(where: { $0.id == rowID }) else {
            return false
        }
        return expandedThreads.contains(row.threadId)
    }

    /// The loaded messages of a list row's conversation, oldest first.
    ///
    /// - Parameter rowID: The list row.
    /// - Returns: The messages; empty when not loaded.
    public func children(of rowID: UInt64) -> [MessageRow] {
        guard let row = rows.first(where: { $0.id == rowID }) else {
            return []
        }
        return childrenByThread[row.threadId] ?? []
    }

    /// Expand a conversation and load its messages off the main thread.
    /// Does nothing for rows without children.
    ///
    /// - Parameter rowID: The list row.
    public func expand(_ rowID: UInt64) async {
        guard let row = rows.first(where: { $0.id == rowID }), hasChildren(row) else {
            return
        }
        expandedThreads.insert(row.threadId)
        await loadChildren(of: [row.threadId])
    }

    /// Collapse a conversation; a selected child of it gives the selection to its row.
    ///
    /// - Parameter rowID: The list row.
    public func collapse(_ rowID: UInt64) {
        guard let row = rows.first(where: { $0.id == rowID }) else {
            return
        }
        expandedThreads.remove(row.threadId)
        if case .child(let selectedRow, _) = selection, selectedRow == rowID {
            selection = .conversation(rowID)
        }
    }

    /// Record a read state change of child messages.
    ///
    /// - Parameters:
    ///   - ids: The messages.
    ///   - read: The new state.
    ///   - isStored: Whether the core has it already; `false` when it is
    ///     shown before, until `readIsStored`.
    public func setChildrenRead(_ ids: [UInt64], read: Bool, isStored: Bool = true) {
        let changed: Set<UInt64> = Set(ids)
        if isStored {
            unstoredRead.subtract(changed)
        } else {
            unstoredRead.formUnion(changed)
        }
        for row in rows where isSearch && changed.contains(row.id) {
            var marked: MessageRow = row
            marked.isRead = read
            marks.note(row, as: marked)
        }
        for thread in childrenByThread.keys {
            guard var messages = childrenByThread[thread] else {
                continue
            }
            for index in messages.indices where changed.contains(messages[index].id) {
                messages[index].isRead = read
            }
            childrenByThread[thread] = messages
        }
    }

    /// The core stored that messages are read, which the list showed before.
    ///
    /// - Parameter ids: The messages (`setChildrenRead`).
    func readIsStored(_ ids: [UInt64]) {
        unstoredRead.subtract(ids)
        // A window being read now can be from before that.
        edits += 1
    }

    /// Forget the marks of rows a search found just now, but not a mark the core may not have stored yet.
    ///
    /// - Parameter found: The rows, as they were read.
    private func forgetMarks(of found: [MessageRow]) {
        marks.forget(found.lazy.map(\.id).filter { [unstoredRead] id in !unstoredRead.contains(id) })
    }

    /// A search result with what the list shows of it before the core stored it.
    ///
    /// - Parameter row: The result, as it was read.
    /// - Returns: The row to list.
    private func asShown(_ row: MessageRow) -> MessageRow {
        var shown: MessageRow = row
        shown.isRead = row.isRead || unstoredRead.contains(row.id)
        return shown
    }

    /// Load the messages of conversations off the main thread; a failure leaves them as they were.
    ///
    /// - Parameter threads: The thread ids.
    private func loadChildren(of threads: [Int64]) async {
        let service: MailService = self.service
        let generation: Int = self.generation
        for thread in threads {
            // The conversation as it opens from its row in this list.
            let opened: MessageRow? = rows.first { $0.threadId == thread }
            guard
                let messages = try? await Background.run({
                    try service.threadMessages(threadId: thread, openedMessage: opened?.id, openedFrom: opened?.mailboxId)
                }),
                generation == self.generation, expandedThreads.contains(thread)
            else {
                continue
            }
            childrenByThread[thread] = messages
        }
    }

    /// The selected row, if loaded.
    public var selectedRow: MessageRow? {
        guard let selectedID else {
            return nil
        }
        return rows.first { $0.id == selectedID }
    }

    /// Switch to a new source, clear the selection and the quick filters,
    /// and load its first window.
    ///
    /// - Parameter source: What to show.
    public func show(_ source: ListSource) async {
        filters = []
        await restart(source)
    }

    /// Switch quick filters on or off for the shown source, clear the
    /// selection and load the first window again. Sources that list no
    /// conversations (search, the Outbox) take no filters.
    ///
    /// - Parameter filters: The filters that are on from now.
    public func setFilters(_ filters: Set<QuickFilter>) async {
        guard showsConversations, filters != self.filters else {
            return
        }
        self.filters = filters
        await restart(source)
    }

    /// Start a source from its first window with nothing selected.
    ///
    /// - Parameter source: What to show.
    private func restart(_ source: ListSource) async {
        generation += 1
        edits += 1
        self.source = source
        keptThreads = []
        rows = []
        selection = nil
        multi.clear()
        expandedThreads = []
        childrenByThread = [:]
        reachedEnd = false
        searchTotal = nil
        searchCorrections = []
        searchHighlight = nil
        loadError = nil
        isLoading = false
        pageLoad = nil
        moves.clear()
        marks = SearchMarks()
        unstoredRead = []
        unsettled = []
        settling = nil
        isOutdated = false
        await loadMore()
    }

    /// Fetch the next window and append it. Does nothing at the end or while
    /// loading. A window read while the rows changed locally (a row removed
    /// or changed) is dropped and read again from the new end. It waits for
    /// moved rows to be settled, because rows that left the search shift the
    /// end. Where a search goes on is found by the rows (`SearchRead`), and it
    /// is complete only once all results were read together: mail that arrived
    /// or changed its rank can be above the last window.
    public func loadMore() async {
        guard !isLoading, !reachedEnd else {
            return
        }
        _ = await beginPageLoad().value
    }

    /// Fetch the next window, or wait for the one being fetched.
    ///
    /// - Returns: `false` when it could not be read or the list shows something else by then.
    func readOn() async -> Bool {
        guard !reachedEnd else {
            return true
        }
        switch await (pageLoad ?? beginPageLoad()).value {
        case .loaded:
            return true
        case .failed, .dropped:
            return false
        }
    }

    /// How the fetch of a window ended.
    private enum PageLoad: Sendable {
        /// Its rows are in the list, this many of them new.
        case loaded(added: Int)
        /// It could not be read (`loadError`).
        case failed
        /// The list shows something else by now.
        case dropped
    }

    /// Start to fetch the next window. Only while none is being fetched.
    ///
    /// - Parameter wholeSearch: Whether to read a search from the first
    ///   result to the last instead, with what is new between the listed rows.
    /// - Returns: The fetch, for everybody who waits for it.
    private func beginPageLoad(wholeSearch: Bool = false) -> Task<PageLoad, Never> {
        isLoading = true
        let load: Task<PageLoad, Never> = Task { [generation, source] in
            await loadPage(of: source, generation: generation, wholeSearch: wholeSearch)
        }
        pageLoad = load
        return load
    }

    /// Fetch the next window and add it to the rows (`loadMore`).
    ///
    /// - Parameters:
    ///   - source: What the list showed when it was asked for.
    ///   - generation: `generation` then.
    ///   - wholeSearch: See `beginPageLoad`.
    /// - Returns: How it ended.
    private func loadPage(of source: ListSource, generation: Int, wholeSearch: Bool) async -> PageLoad {
        guard generation == self.generation else {
            return .dropped
        }
        do {
            let next: NextPage?
            switch source {
            case .search:
                next = try await readResults(of: source, generation: generation, whole: wholeSearch)
            case .none, .mailbox, .mailboxes, .smart, .outbox:
                next = try await readNextPage(of: source, generation: generation)
            }
            guard let next else {
                return .dropped
            }
            isLoading = false
            pageLoad = nil
            loadError = nil
            let added: Int = next.rows.count - rows.count
            rows = isSearch ? next.rows.map(asShown) : next.rows
            forgetMarks(of: next.page.rows)
            multi.prune(rows.map(\.id))
            reachedEnd = next.reachesEnd
            if let total = next.page.total {
                searchTotal = total + UInt64(next.keptCount)
            }
            if next.offset == 0 {
                searchCorrections = next.page.corrections
                searchHighlight = next.page.highlight
            }
            return .loaded(added: added)
        } catch {
            guard generation == self.generation else {
                return .dropped
            }
            isLoading = false
            pageLoad = nil
            loadError = ErrorText.describe(error)
            return .failed
        }
    }

    /// A window that was read, with the rows as they are with it.
    private struct NextPage {
        /// The window.
        let page: Page
        /// How many rows are before it.
        let offset: Int
        /// The rows listed before and the new ones.
        let rows: [MessageRow]
        /// Whether there are none after it.
        let reachesEnd: Bool
        /// Search only: how many of the rows are listed though they are not found any more.
        var keptCount: Int = 0

        /// A window of a mailbox: what is new in it goes to the end.
        ///
        /// - Parameters:
        ///   - page: The window.
        ///   - offset: How many rows are before it.
        ///   - limit: How many were asked for.
        ///   - listed: The rows listed.
        init(_ page: Page, offset: Int, limit: Int, after listed: [MessageRow]) {
            let known: Set<UInt64> = Set(listed.map(\.id))
            self.page = page
            self.offset = offset
            rows = listed + page.rows.filter { !known.contains($0.id) }
            reachesEnd = page.rows.count < limit
        }

        /// A window of a search.
        ///
        /// - Parameters:
        ///   - page: The window.
        ///   - read: The same, as it is held against the rows.
        ///   - listed: The rows listed.
        ///   - left: Those of them that leave.
        ///   - kept: Those that stay without being found, as they are now.
        init(
            _ page: Page, read: SearchRead, into listed: [MessageRow], without left: Set<UInt64> = [],
            keeping kept: [UInt64: MessageRow] = [:]
        ) {
            self.page = page
            offset = read.offset
            rows = read.merged(
                into: listed.filter { !left.contains($0.id) }.map { row in kept[row.id].map(row.updated(to:)) ?? row })
            reachesEnd = read.reachesEnd
            keptCount = read.keptCount(in: rows)
        }
    }

    /// Read the window of a mailbox list that follows the rows.
    ///
    /// - Parameters:
    ///   - source: The list.
    ///   - generation: `generation` when it was asked for.
    /// - Returns: The window; `nil` when the list shows something else by then.
    /// - Throws: The core's error.
    private func readNextPage(of source: ListSource, generation: Int) async throws -> NextPage? {
        while true {
            let edits: Int = self.edits
            let offset: Int = rows.count
            let page: Page = try await fetch(source: source, offset: UInt32(offset), limit: pageSize)
            guard generation == self.generation else {
                return nil
            }
            if edits == self.edits {
                return NextPage(page, offset: offset, limit: Int(pageSize), after: rows)
            }
        }
    }

    /// Read the results that follow the listed ones: from the last listed one
    /// on, when that is not where they go on from a window further up, else
    /// from the first result. When the end is reached every result is read,
    /// to find what the windows left out.
    ///
    /// - Parameters:
    ///   - source: The search.
    ///   - generation: `generation` when it was asked for.
    ///   - whole: Whether to read every result, from the first on.
    /// - Returns: The results; `nil` when the list shows something else by then.
    /// - Throws: The core's error.
    private func readResults(of source: ListSource, generation: Int, whole: Bool) async throws -> NextPage? {
        var whole: Bool = whole
        var total: Int = Int(searchTotal ?? 0)
        for overlap in whole ? [] : [1, 1 + Int(pageSize)] {
            while let settling {
                _ = await settling.value
            }
            let (edits, reload): (Int, Int) = (self.edits, shownReload)
            let offset: Int = rows.count - overlap
            guard generation == self.generation, offset > 0 else {
                break
            }
            let limit: Int = overlap + Int(pageSize)
            let page: Page = try await fetch(source: source, offset: UInt32(offset), limit: UInt32(limit))
            guard generation == self.generation else {
                return nil
            }
            let reachesEnd: Bool = page.reachesEnd(offset: offset, limit: limit)
            let read: SearchRead = SearchRead(rows: page.rows, offset: offset, reachesEnd: reachesEnd)
            if read.reachesEnd {
                whole = true
                total = Int(page.total ?? 0)
                break
            }
            if edits == self.edits, reload == shownReload, read.goesOn(from: rows) {
                return NextPage(page, read: read, into: rows)
            }
        }
        while true {
            guard
                let (page, read) = try await readFromTheTop(
                    of: source, generation: generation, atLeast: whole ? total + Int(pageSize) : 0,
                    until: { [self, whole] read in !whole && (rows.isEmpty || read.finds(anyOf: rows)) })
            else {
                return nil
            }
            let (edits, reload): (Int, Int) = (self.edits, shownReload)
            let missing: Set<UInt64> = read.gone(from: rows)
            let staying: [UInt64: MessageRow] = try await stayingMarked(missing, in: source)
            var left: Set<UInt64> = missing.subtracting(staying.keys)
            guard generation == self.generation else {
                return nil
            }
            guard edits == self.edits, reload == shownReload else {
                continue
            }
            if let selectedID, left.remove(selectedID) != nil {
                // Reading on does not close what is open: `settle` takes the
                // row away and says where the cursor goes.
                unsettled.insert(selectedID)
            }
            unsettled.subtract(left)
            return NextPage(page, read: read, into: rows, without: left, keeping: staying)
        }
    }

    /// Of the rows the search does not find any more, those that stay on the
    /// list. One that was marked here does when that is why it is missing:
    /// the search finds it with the flags it had before (`SearchMarks`), it
    /// has those it was given here, and it is in the mailboxes the row says.
    ///
    /// - Parameters:
    ///   - missing: The rows (`SearchRead.gone`).
    ///   - source: The search.
    /// - Returns: Those that stay, as they are now; all others leave.
    /// - Throws: The core's error.
    private func stayingMarked(_ missing: Set<UInt64>, in source: ListSource) async throws -> [UInt64: MessageRow] {
        guard case .search(let query, let sort) = source else {
            return [:]
        }
        let marks: SearchMarks = self.marks
        let marked: [MessageRow] = rows.filter { missing.contains($0.id) && !unsettled.contains($0.id) && marks.before($0.id) != nil }
        let current: [UInt64: MessageRow] = try await stillFound(
            marked.map(\.id), by: query, sort: sort, assuming: marked.compactMap { marks.before($0.id) })
        let mailboxes: [UInt64: Set<Int64>] = Dictionary(marked.map { ($0.id, Set($0.mailboxIds)) }) { first, _ in first }
        return current.filter { id, now in
            marks.hold(for: now) && !now.mailboxIds.isEmpty && Set(now.mailboxIds) == mailboxes[id]
        }
    }

    /// Read a search from the first result on: the listed rows and a window
    /// more, for mail that arrived moves them down, and every result when that
    /// is not enough. A read that overlaps a local change or a reload is made again.
    ///
    /// - Parameters:
    ///   - source: The search.
    ///   - generation: `generation` when it was asked for.
    ///   - atLeast: How many results to read at least.
    ///   - isEnough: Whether a read that did not come to the end says enough.
    /// - Returns: The read; `nil` when the list shows something else by then.
    /// - Throws: The core's error.
    private func readFromTheTop(
        of source: ListSource, generation: Int, atLeast: Int, until isEnough: (SearchRead) -> Bool
    ) async throws -> (page: Page, read: SearchRead)? {
        var limit: Int = atLeast
        while true {
            while let settling {
                _ = await settling.value
            }
            let (edits, reload): (Int, Int) = (self.edits, shownReload)
            limit = max(limit, rows.count + Int(pageSize))
            let page: Page = try await fetch(source: source, offset: 0, limit: UInt32(limit))
            guard generation == self.generation else {
                return nil
            }
            guard edits == self.edits, reload == shownReload else {
                continue
            }
            let read: SearchRead = SearchRead(rows: page.rows, offset: 0, reachesEnd: page.reachesEnd(offset: 0, limit: limit))
            if read.reachesEnd || isEnough(read) {
                return (page, read)
            }
            limit = max(2 * limit, Int(page.total ?? 0) + Int(pageSize))
        }
    }

    /// Load the next window when `id` is within `prefetchDistance` of the end.
    ///
    /// - Parameter id: A row that became visible or selected.
    public func loadMoreIfNeeded(near id: UInt64) async {
        guard let index = rows.firstIndex(where: { $0.id == id }),
            index >= rows.count - Self.prefetchDistance
        else {
            return
        }
        await loadMore()
    }

    /// Re-fetch the loaded part of the list (at least one window, one extra row
    /// so a restored message fits) and keep the selection when it is still
    /// there. Expanded conversations still listed keep their expansion and get
    /// fresh messages; a selected child that is gone gives the selection to its row.
    /// A conversation whose row stands for another message now (one arrived, or
    /// its newest left) is the same one: it stays selected, with its child.
    ///
    /// The rows are read off the main thread, so a read can overlap a local
    /// change (a row archived or starred meanwhile) and hold the rows from
    /// before it. Such a read is dropped and made again, until one completes
    /// with no local change in between: an archived row does not come back,
    /// and what the reload was asked for still shows. A reload that finishes
    /// after one started later than it is dropped too.
    public func reload() async {
        let generation: Int = self.generation
        let source: ListSource = self.source
        reloadsStarted += 1
        let number: Int = reloadsStarted
        do {
            var page: Page
            var limit: UInt32
            var edits: Int
            repeat {
                edits = self.edits
                limit = max(pageSize, UInt32(rows.count) + 1)
                page = try await fetch(source: source, offset: 0, limit: limit)
                guard generation == self.generation, number > shownReload else {
                    return
                }
            } while edits != self.edits
            shownReload = number
            isOutdated = false
            if settling == nil {
                unsettled = []
            }
            let selectedThread: Int64? = showsConversations ? selectedRow?.threadId : nil
            rows = page.rows
            forgetMarks(of: page.rows)
            multi.prune(rows.map(\.id))
            reachedEnd = page.reachesEnd(offset: 0, limit: Int(limit))
            if let total = page.total {
                searchTotal = total
            }
            searchCorrections = page.corrections
            searchHighlight = page.highlight
            loadError = nil
            if let selected = selection, !rows.contains(where: { $0.id == selected.rowID }) {
                let row: UInt64? = rows.first { $0.threadId == selectedThread }?.id
                switch selected {
                case .conversation:
                    selection = row.map(ListItem.conversation)
                case .child(_, let message):
                    selection = row.map { .child(row: $0, message: message) }
                }
            }
            let listed: Set<Int64> = Set(rows.filter(hasChildren).map(\.threadId))
            expandedThreads = expandedThreads.intersection(listed)
            childrenByThread = childrenByThread.filter { expandedThreads.contains($0.key) }
            await loadChildren(of: expandedThreads.sorted())
            if let child = selection, case .child = child, !visible.items.contains(child) {
                selection = .conversation(child.rowID)
            }
        } catch {
            guard generation == self.generation else {
                return
            }
            if number > shownReload {
                isOutdated = isSearch
            }
            loadError = ErrorText.describe(error)
        }
    }

    /// The selected conversations in list order.
    public var selectedRows: [MessageRow] {
        rows.filter { multi.contains($0.id) }
    }

    /// Select every row (⌘A): load the remaining windows first, going on
    /// with the one being fetched, then select. The selection stays as it is
    /// when a window cannot be read, or when the list shows something else
    /// before all of them are there: part of a list, or another one, is
    /// never taken for all of it.
    ///
    /// Of a search that is every result, and a row that is not found any
    /// more only because it was marked here (`stayingMarked`). Nothing is
    /// selected while the list may still have mail that was moved away
    /// (`mayListMovedMail`, `isOutdated`).
    ///
    /// - Parameter isWanted: Whether it is still to be done, asked once all windows are there.
    /// - Returns: Whether every row is selected now.
    func selectAll(while isWanted: @MainActor () -> Bool = { true }) async -> Bool {
        guard !isOutdated, isSearch ? await loadWholeSearch() : await loadRest() else {
            return false
        }
        guard !isOutdated, !mayListMovedMail, isWanted() else {
            return false
        }
        multi.selectAll(rows.map(\.id))
        return true
    }

    /// Load the windows of a mailbox list that are not there yet.
    ///
    /// - Returns: `false` when one cannot be read or the list shows something else by then.
    private func loadRest() async -> Bool {
        let generation: Int = self.generation
        while !reachedEnd {
            let load: PageLoad = await (pageLoad ?? beginPageLoad()).value
            guard generation == self.generation else {
                return false
            }
            switch load {
            case .loaded(let added):
                // Nothing new and not the end: the list shifted under the read.
                guard added > 0 || reachedEnd else {
                    return false
                }
            case .failed, .dropped:
                return false
            }
        }
        return true
    }

    /// Read a search from the first result to the last, also when the end was
    /// loaded: mail can have arrived anywhere in it, and left it.
    ///
    /// - Returns: `false` when it cannot be read or the list shows something else by then.
    private func loadWholeSearch() async -> Bool {
        let generation: Int = self.generation
        while let pageLoad {
            _ = await pageLoad.value
        }
        guard generation == self.generation else {
            return false
        }
        switch await beginPageLoad(wholeSearch: true).value {
        case .loaded:
            return generation == self.generation
        case .failed, .dropped:
            return false
        }
    }

    /// Search only: whether rows that were moved are listed of which it is not
    /// known whether they are still found, because the search could not be
    /// read or is being read (`settle`).
    var mayListMovedMail: Bool {
        !unsettled.isEmpty
    }

    /// Select a list row by id.
    ///
    /// - Parameter id: The row id, or `nil` to clear the selection.
    public func select(_ id: UInt64?) {
        selection = id.map(ListItem.conversation)
        keepSelectedThread()
    }

    /// Under quick filters, remember the selected row's conversation so it
    /// stays listed when it stops matching.
    private func keepSelectedThread() {
        guard !filters.isEmpty, let row = selectedRow else {
            return
        }
        keptThreads.insert(row.threadId)
    }

    /// Select a child row of an expanded conversation.
    ///
    /// - Parameters:
    ///   - rowID: The conversation's list row.
    ///   - messageID: The message.
    public func selectChild(row rowID: UInt64, message messageID: UInt64) {
        selection = .child(row: rowID, message: messageID)
        keepSelectedThread()
    }

    /// The visible row `delta` steps from the selection (through children),
    /// clamped to the list. With no selection any step picks the first row.
    ///
    /// - Parameter delta: Steps; positive moves down.
    /// - Returns: The target, or `nil` for an empty list.
    public func neighbour(by delta: Int) -> ListItem? {
        visible.neighbour(of: selection, by: delta)
    }

    /// Remove a row (after archive or trash) and pick the row to open next.
    ///
    /// - Parameter id: The message id.
    /// - Returns: The id that should be opened next (see
    ///   `ListSelection.cursorAfterRemoving`): the row above while unread mail
    ///   remains above, else the following row, else the previous one; `nil`
    ///   when the list became empty or the row was not selected.
    @discardableResult
    public func remove(_ id: UInt64) -> UInt64? {
        guard let index = rows.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let wasSelected: Bool = selectedID == id
        let next: UInt64? = nextAfterRemoving([id])
        rows.remove(at: index)
        unsettled.remove(id)
        edits += 1
        multi.prune(rows.map(\.id))
        guard wasSelected else {
            return nil
        }
        selection = nil
        return next
    }

    /// Where the cursor goes after rows were removed or moved
    /// (`ListSelection.cursorAfterRemoving`). Rows moved before in this
    /// search count as gone, though they are listed.
    ///
    /// - Parameters:
    ///   - removed: The rows, still listed.
    ///   - leaving: Other rows that leave at the same time.
    /// - Returns: The row; `nil` when there is none to go to.
    func nextAfterRemoving(_ removed: Set<UInt64>, leaving: Set<UInt64> = []) -> UInt64? {
        let gone: Set<UInt64> = moves.rows.union(leaving).subtracting(removed)
        return ListSelection.cursorAfterRemoving(
            removed, from: rows.map(\.id).filter { !gone.contains($0) }, unread: unreadIDs)
    }

    /// The search results whose folders a command changed.
    ///
    /// - Parameters:
    ///   - done: The rows it was carried out on, as they were before.
    ///   - scope: What each stood for: with a conversation go its other
    ///     messages with a copy in the same mailbox, and no others.
    ///   - label: The label it took off; `nil` for a command that went
    ///     through the mailbox of each row.
    /// - Returns: The rows.
    func rowsChanged(with done: [MessageRow], of scope: RowScope, label: Int64? = nil) -> Set<UInt64> {
        let ids: Set<UInt64> = Set(done.map(\.id))
        switch scope {
        case .message:
            return ids
        case .conversation:
            return ids.union(
                rows.filter { row in
                    done.contains { changed in
                        changed.threadId == row.threadId && (label ?? changed.mailboxId).map(row.mailboxIds.contains) ?? false
                    }
                }.map(\.id))
        }
    }

    /// Remember rows moved to another folder from these search results; they are to be settled (`settle`).
    ///
    /// - Parameters:
    ///   - moved: The rows (`rowsChanged`).
    ///   - done: The rows the command was carried out on, as they were before.
    ///   - actions: The core's actions.
    func noteMoved(_ moved: Set<UInt64>, with done: [MessageRow], by actions: [Int64]) {
        let sources: Set<Int64> = Set(done.compactMap(\.mailboxId))
        let before: [(UInt64, Set<Int64>)] = (done + rows.filter { moved.contains($0.id) }).map { row in
            (row.id, sources.intersection(row.mailboxIds))
        }
        moves.note(Dictionary(before) { first, _ in first }, by: actions)
        unsettled.formUnion(moved)
        // An answer on its way now says nothing about these rows, or is from before the move.
        edits += 1
    }

    /// Undo took a move back: the cursor may go to its rows again.
    ///
    /// - Parameter actions: The core's actions.
    func forgetMoves(by actions: [Int64]) {
        moves.forget(actions)
    }

    /// Undo came too late for a part of a move: the cursor may go to the rows
    /// that came back. Call it once the list was read again; when that failed
    /// nobody knows which did, and it goes on past all of them.
    ///
    /// - Parameters:
    ///   - actions: The core's actions.
    ///   - messageID: The row Undo goes back to when all of them come back.
    /// - Returns: The row it goes back to now: that one or else the first
    ///   that came back; `nil` when none is known to have.
    func forgetReturnedMoves(by actions: [Int64], of messageID: UInt64) -> UInt64? {
        guard isSearch else {
            // A mailbox lists only what it holds, so this one came back if it is listed.
            return messageID
        }
        guard !isOutdated else {
            return nil
        }
        let returned: Set<UInt64> = moves.forgetReturned(actions, in: rows)
        return returned.contains(messageID) ? messageID : rows.first { returned.contains($0.id) }?.id
    }

    /// Ask the search again about rows whose folders changed: one that is
    /// still found is shown as it is now, one that is not leaves the list.
    /// The other rows stay as they are, also those that would leave with
    /// `reload` (under `is:unread` a message leaves by being opened). When the
    /// search cannot answer all rows stay, and the next answer settles them.
    /// When none that is found may be left, the results there are now are read.
    ///
    /// Like `reload`, an answer that overlaps a local change or a reload is
    /// asked for again. Rows given meanwhile are settled by the same answer.
    ///
    /// - Parameter changed: The rows (`rowsChanged`).
    /// - Returns: The row under the cursor when it left; `nil` when it did
    ///   not, or the list shows something else by then.
    func settle(_ changed: Set<UInt64>) async -> CursorLoss? {
        guard case .search(let query, let sort) = source else {
            return nil
        }
        unsettled.formUnion(changed)
        // An answer on its way now can be from before the change.
        edits += 1
        let task: Task<CursorLoss?, Never> =
            settling ?? Task { [generation] in await askAboutUnsettled(in: query, sort: sort, generation: generation) }
        settling = task
        return await task.value
    }

    /// Carry out `settle` for all rows that wait for it.
    ///
    /// - Parameters:
    ///   - query: The search.
    ///   - sort: Its order.
    ///   - generation: `generation` when it was asked for.
    /// - Returns: See `settle`.
    private func askAboutUnsettled(in query: String, sort: SearchResultsSort, generation: Int) async -> CursorLoss? {
        var found: [UInt64: MessageRow]
        var (edits, reload): (Int, Int)
        repeat {
            guard generation == self.generation else {
                return nil
            }
            (edits, reload) = (self.edits, shownReload)
            do {
                found = try await stillFound(rows.map(\.id).filter(unsettled.contains), by: query, sort: sort)
            } catch {
                if generation == self.generation {
                    settling = nil
                }
                return nil
            }
        } while edits != self.edits || reload != shownReload
        guard generation == self.generation else {
            return nil
        }
        let left: Set<UInt64> = unsettled.intersection(rows.map(\.id)).subtracting(found.keys)
        var loss: CursorLoss?
        if let selectedID, left.contains(selectedID) {
            loss = CursorLoss(row: selectedID, next: nextAfterRemoving([selectedID], leaving: left))
            selection = nil
        }
        rows = rows.filter { !left.contains($0.id) }.map { row in found[row.id].map { asShown(row.updated(to: $0)) } ?? row }
        multi.prune(rows.map(\.id))
        searchTotal = searchTotal.map { $0 - min($0, UInt64(left.count)) }
        unsettled = []
        settling = nil
        self.edits += 1
        if !left.isEmpty, canFindOthers(in: sort) {
            reachedEnd = false
            await loadMore()
        }
        return loss
    }

    /// Whether a search can have results that are not listed, now that rows
    /// left: windows not read yet when the list is empty, and by date the
    /// mail found by meaning alone, which comes when no message with the
    /// words is found. A row marked here can be listed without being found
    /// (`SearchMarks`), so it does not count.
    ///
    /// - Parameter sort: The order.
    /// - Returns: Whether to read on.
    private func canFindOthers(in sort: SearchResultsSort) -> Bool {
        switch sort {
        case .relevance:
            return rows.isEmpty
        case .newestFirst, .oldestFirst:
            return rows.allSatisfy { marks.before($0.id) != nil }
        }
    }

    /// Which of some messages a search finds now.
    ///
    /// - Parameters:
    ///   - ids: The messages.
    ///   - query: The search.
    ///   - sort: Its order.
    ///   - assumed: Flags some of them are taken to have instead of their own.
    /// - Returns: The rows of those found, as they are now, without an excerpt.
    /// - Throws: The core's error.
    private func stillFound(
        _ ids: [UInt64], by query: String, sort: SearchResultsSort, assuming assumed: [AssumedFlags] = []
    ) async throws -> [UInt64: MessageRow] {
        guard !ids.isEmpty else {
            return [:]
        }
        let service: MailService = self.service
        let zone: Int32 = Int32(TimeZone.current.secondsFromGMT())
        let rows: [MessageRow] = try await Background.run {
            try service.searchAmong(
                query: query, sort: sort.core, utcOffsetSeconds: zone, messageIds: ids, assumed: assumed)
        }
        return Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }
    }

    /// The loaded rows that are unread.
    public var unreadIDs: Set<UInt64> {
        Set(rows.lazy.filter { !$0.isRead }.map(\.id))
    }

    /// Change one loaded row in place.
    ///
    /// - Parameters:
    ///   - id: The message id.
    ///   - change: Applied to the row when it is loaded.
    public func update(_ id: UInt64, _ change: (inout MessageRow) -> Void) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else {
            return
        }
        let row: MessageRow = rows[index]
        change(&rows[index])
        if isSearch {
            marks.note(row, as: rows[index])
        }
        edits += 1
    }

    /// Development snapshots only (`RIMU_SNAPSHOT_SEARCH_SAMPLE`): mark the
    /// last rows of the shown search results as found by meaning alone and
    /// set corrected words, in memory, as a core with semantic search would.
    ///
    /// - Parameters:
    ///   - meaningOnlyCount: How many rows, from the end, become meaning-only.
    ///   - corrections: The corrected words to show; `nil` keeps the core's.
    func showSnapshotSample(meaningOnlyCount: Int, corrections: [SearchCorrection]?) {
        guard isSearch else {
            return
        }
        let first: Int = max(0, rows.count - meaningOnlyCount)
        for index in rows.indices {
            rows[index].meaningOnly = index >= first
        }
        if let corrections {
            searchCorrections = corrections
        }
    }

    /// One fetched window.
    private struct Page: Sendable {
        /// The rows.
        let rows: [MessageRow]
        /// Total hits for searches.
        let total: UInt64?
        /// Corrected words, for searches.
        var corrections: [SearchCorrection] = []
        /// The matched words, for searches.
        var highlight: SearchHighlight?

        /// Whether there is nothing after this window. A search says how many
        /// results it has; one of them can lack its row, when its message was just deleted.
        ///
        /// - Parameters:
        ///   - offset: How many rows were skipped.
        ///   - limit: How many were asked for.
        /// - Returns: `false` when there is more.
        func reachesEnd(offset: Int, limit: Int) -> Bool {
            total.map { offset + limit >= Int($0) } ?? (rows.count < limit)
        }
    }

    /// Fetch one window of a source off the main thread.
    ///
    /// - Parameters:
    ///   - source: What to fetch.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The window.
    /// - Throws: The core's error.
    private func fetch(source: ListSource, offset: UInt32, limit: UInt32) async throws -> Page {
        let service: MailService = self.service
        if !filters.isEmpty {
            return try await fetchFiltered(source: source, offset: offset, limit: limit)
        }
        switch source {
        case .none, .outbox:
            return Page(rows: [], total: nil)
        case .mailbox(let id):
            return try await Background.run {
                Page(rows: try service.mailboxConversations(mailboxId: id, offset: offset, limit: limit), total: nil)
            }
        case .mailboxes(let ids):
            return try await Background.run {
                Page(rows: try service.mailboxesConversations(mailboxIds: ids, offset: offset, limit: limit), total: nil)
            }
        case .smart(let kind):
            return try await Background.run {
                Page(rows: try service.smartConversations(kind: kind, offset: offset, limit: limit), total: nil)
            }
        case .search(let query, let sort):
            let zone: Int32 = Int32(TimeZone.current.secondsFromGMT())
            return try await Background.run {
                let results: SearchResults = try service.searchSorted(
                    query: query, sort: sort.core, utcOffsetSeconds: zone, offset: offset, limit: limit)
                return Page(rows: results.rows, total: results.total, corrections: results.corrections, highlight: results.highlight)
            }
        }
    }

    /// Fetch one window of a mailbox source under the quick filters that are on.
    ///
    /// - Parameters:
    ///   - source: What to fetch.
    ///   - offset: Rows to skip.
    ///   - limit: Rows to return at most.
    /// - Returns: The window; empty for sources that take no filters.
    /// - Throws: The core's error.
    private func fetchFiltered(source: ListSource, offset: UInt32, limit: UInt32) async throws -> Page {
        let service: MailService = self.service
        let filter: ListFilter = QuickFilter.core(filters)
        let keep: [Int64] = keptThreads.sorted()
        switch source {
        case .none, .outbox, .search:
            return Page(rows: [], total: nil)
        case .mailbox(let id):
            return try await Background.run {
                Page(
                    rows: try service.mailboxConversationsFiltered(
                        mailboxId: id, filter: filter, keepThreads: keep, offset: offset, limit: limit),
                    total: nil)
            }
        case .mailboxes(let ids):
            return try await Background.run {
                Page(
                    rows: try service.mailboxesConversationsFiltered(
                        mailboxIds: ids, filter: filter, keepThreads: keep, offset: offset, limit: limit),
                    total: nil)
            }
        case .smart(let kind):
            return try await Background.run {
                Page(
                    rows: try service.smartConversationsFiltered(
                        kind: kind, filter: filter, keepThreads: keep, offset: offset, limit: limit),
                    total: nil)
            }
        }
    }
}
