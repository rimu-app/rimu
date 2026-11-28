import Foundation
import Observation
import ShideCore

/// What the message list shows.
public enum ListSource: Equatable, Sendable {
    /// Nothing (no accounts yet).
    case none
    /// A mailbox, newest first.
    case mailbox(id: Int64)
    /// A unified smart mailbox across accounts, newest first.
    case smart(SmartMailbox)
    /// Search results for a query, best first.
    case search(query: String)
}

/// The rows of the message list, loaded in windows, and the selected row.
///
/// Mailboxes and smart mailboxes list conversations (one row per thread,
/// its newest message, `threadCount` messages); search lists messages.
@MainActor
@Observable
public final class MessageListModel {
    /// The default window size.
    public static let defaultPageSize: UInt32 = 100
    /// Start loading the next window when the user is this close to the end.
    public static let prefetchDistance: Int = 20

    /// What the list shows.
    public private(set) var source: ListSource = .none
    /// The loaded rows.
    public private(set) var rows: [MessageRow] = []
    /// The selected (open) message.
    public private(set) var selectedID: UInt64?
    /// Whether a window is being fetched.
    public private(set) var isLoading: Bool = false
    /// Whether every row has been loaded.
    public private(set) var reachedEnd: Bool = false
    /// Total hits for a search; `nil` for mailboxes.
    public private(set) var searchTotal: UInt64?
    /// The last load error, shown above the list.
    public private(set) var loadError: String?

    /// Rows per window.
    @ObservationIgnored public let pageSize: UInt32
    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Bumped whenever the source changes, so late results of an old source are dropped.
    @ObservationIgnored private var generation: Int = 0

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
        case .smart, .search, .none:
            return nil
        }
    }

    /// Whether rows stand for conversations (mailboxes and smart mailboxes);
    /// search results are single messages.
    public var showsConversations: Bool {
        switch source {
        case .mailbox, .smart:
            return true
        case .search, .none:
            return false
        }
    }

    /// Whether the list shows search results.
    public var isSearch: Bool {
        switch source {
        case .search:
            return true
        case .mailbox, .smart, .none:
            return false
        }
    }

    /// The selected row, if loaded.
    public var selectedRow: MessageRow? {
        guard let selectedID else {
            return nil
        }
        return rows.first { $0.id == selectedID }
    }

    /// Switch to a new source, clear the selection and load its first window.
    ///
    /// - Parameter source: What to show.
    public func show(_ source: ListSource) async {
        generation += 1
        self.source = source
        rows = []
        selectedID = nil
        reachedEnd = false
        searchTotal = nil
        loadError = nil
        isLoading = false
        await loadMore()
    }

    /// Fetch the next window and append it. Does nothing at the end or while loading.
    public func loadMore() async {
        guard !isLoading, !reachedEnd else {
            return
        }
        let generation: Int = self.generation
        let source: ListSource = self.source
        let offset: UInt32 = UInt32(rows.count)
        isLoading = true
        do {
            let page: Page = try await fetch(source: source, offset: offset, limit: pageSize)
            guard generation == self.generation else {
                return
            }
            isLoading = false
            let known: Set<UInt64> = Set(rows.map(\.id))
            rows.append(contentsOf: page.rows.filter { !known.contains($0.id) })
            reachedEnd = page.rows.count < Int(pageSize)
            if let total = page.total {
                searchTotal = total
            }
        } catch {
            guard generation == self.generation else {
                return
            }
            isLoading = false
            loadError = ErrorText.describe(error)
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
    /// so a restored message fits) and keep the selection when it is still there.
    public func reload() async {
        let generation: Int = self.generation
        let source: ListSource = self.source
        let limit: UInt32 = max(pageSize, UInt32(rows.count) + 1)
        do {
            let page: Page = try await fetch(source: source, offset: 0, limit: limit)
            guard generation == self.generation else {
                return
            }
            rows = page.rows
            reachedEnd = page.rows.count < Int(limit)
            if let total = page.total {
                searchTotal = total
            }
            loadError = nil
            if let selectedID, !rows.contains(where: { $0.id == selectedID }) {
                self.selectedID = nil
            }
        } catch {
            guard generation == self.generation else {
                return
            }
            loadError = ErrorText.describe(error)
        }
    }

    /// Select a row by id.
    ///
    /// - Parameter id: The message id, or `nil` to clear the selection.
    public func select(_ id: UInt64?) {
        selectedID = id
    }

    /// The id of the row `delta` steps from the selection, clamped to the list.
    ///
    /// With no selection any step picks the first row.
    ///
    /// - Parameter delta: Steps; positive moves down.
    /// - Returns: The target row id, or `nil` for an empty list.
    public func neighbour(by delta: Int) -> UInt64? {
        guard !rows.isEmpty else {
            return nil
        }
        guard let selectedID, let index = rows.firstIndex(where: { $0.id == selectedID }) else {
            return rows[0].id
        }
        let target: Int = min(max(index + delta, 0), rows.count - 1)
        return rows[target].id
    }

    /// Remove a row (after archive or trash) and pick the row that took its place.
    ///
    /// - Parameter id: The message id.
    /// - Returns: The id that should be opened next: the following row, else the
    ///   previous one; `nil` when the list became empty or the row was not selected.
    @discardableResult
    public func remove(_ id: UInt64) -> UInt64? {
        guard let index = rows.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let wasSelected: Bool = selectedID == id
        rows.remove(at: index)
        guard wasSelected else {
            return nil
        }
        selectedID = nil
        guard !rows.isEmpty else {
            return nil
        }
        return rows[min(index, rows.count - 1)].id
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
        change(&rows[index])
    }

    /// One fetched window.
    private struct Page: Sendable {
        /// The rows.
        let rows: [MessageRow]
        /// Total hits for searches.
        let total: UInt64?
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
        switch source {
        case .none:
            return Page(rows: [], total: nil)
        case .mailbox(let id):
            return try await Background.run {
                Page(rows: try service.mailboxConversations(mailboxId: id, offset: offset, limit: limit), total: nil)
            }
        case .smart(let kind):
            return try await Background.run {
                Page(rows: try service.smartConversations(kind: kind, offset: offset, limit: limit), total: nil)
            }
        case .search(let query):
            return try await Background.run {
                let results: SearchResults = try service.search(query: query, offset: offset, limit: limit)
                return Page(rows: results.rows, total: results.total)
            }
        }
    }
}
