import Foundation
import Observation
import RimuCore

/// The Activity window's filter segments.
public enum ActivityFilter: CaseIterable, Equatable, Sendable {
    /// Running operations and the whole log.
    case all
    /// Only the RUNNING section.
    case running
    /// Only error rows, under "ERRORS · <day>" headers.
    case errors

    /// The segment's title.
    public var title: String {
        switch self {
        case .all:
            return "All"
        case .running:
            return "Running"
        case .errors:
            return "Errors"
        }
    }
}

/// The Activity log: finished events (kept seven days on this Mac), the
/// window's filters and which error rows show their details.
///
/// Entries are held newest first. Loading and every append drop entries
/// older than the retention; the storage writes off the main thread.
@MainActor
@Observable
public final class ActivityLog {
    /// How long entries are kept.
    public static let retention: TimeInterval = 7 * 86_400

    /// The entries, newest first.
    public private(set) var entries: [ActivityEntry] = []
    /// The selected filter segment.
    public var filter: ActivityFilter = .all
    /// The account shown, or `nil` for all accounts.
    public var accountFilter: Int64?
    /// Error rows whose details are open.
    public private(set) var expanded: Set<UUID> = []
    /// Indexing of the account being synced, while sampled.
    public internal(set) var indexing: IndexingProgress?
    /// Indexing for search by meaning, while messages wait for it.
    public internal(set) var meaning: MeaningProgress?
    /// The search model's download, while it runs or after it failed.
    public internal(set) var searchModel: SearchModelState?
    /// The store's statistics for the footer: remembered from the last
    /// launch at first, then as measured.
    public internal(set) var storage: StorageStats?
    /// The message count alone, for the footer while there are no statistics yet.
    public internal(set) var messageCount: UInt64?
    /// The text the "Copy for a bug report" dialog shows, while it is open.
    var report: String?
    /// Development snapshots only: operations shown instead of the real ones.
    public internal(set) var snapshotOperations: [ActivityOperation]?
    /// Development snapshots only: what the "Search by meaning" row shows instead of the real state.
    public internal(set) var snapshotSearchByMeaning: SearchByMeaningRowState?

    /// Where entries are kept.
    @ObservationIgnored private let store: ActivityLogStorage
    /// The clock.
    @ObservationIgnored private let now: @MainActor () -> Date
    /// Where the footer's statistics are remembered between launches.
    @ObservationIgnored let statsMemory: StorageStatsMemory
    /// The measurement of the footer's statistics that is running, if any.
    @ObservationIgnored var statsMeasurement: Task<Void, Never>?

    /// Create a log.
    ///
    /// - Parameters:
    ///   - storage: Where entries are kept.
    ///   - statsMemory: Where the footer's statistics are remembered (memory unless given).
    ///   - now: The clock (tests fix it).
    public init(
        storage: ActivityLogStorage, statsMemory: StorageStatsMemory = MemoryStorageStatsMemory(),
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.store = storage
        self.statsMemory = statsMemory
        self.now = now
    }

    /// Read the stored entries off the main thread, drop those older than
    /// the retention (rewriting the storage without them) and keep the rest
    /// together with anything logged meanwhile.
    public func load() async {
        let store: ActivityLogStorage = self.store
        let stored: [ActivityEntry] = (try? await Background.run { store.load() }) ?? []
        let cutoff: Date = now().addingTimeInterval(-Self.retention)
        let kept: [ActivityEntry] = stored.filter { $0.time >= cutoff }
        if kept.count != stored.count {
            store.replace(with: kept + entries.reversed())
        }
        let known: Set<UUID> = Set(entries.map(\.id))
        entries = (entries + kept.reversed().filter { !known.contains($0.id) }).sorted { $0.time > $1.time }
    }

    /// Log an entry and store it. An error that repeats the newest entry of
    /// the same account (same text and message) is not logged again, unless
    /// the caller knows that it is another one.
    ///
    /// - Parameters:
    ///   - entry: The entry.
    ///   - isNew: Whether an error is new even when it reads like the newest entry.
    public func record(_ entry: ActivityEntry, isNew: Bool = false) {
        if !isNew, entry.status == .error, let last = entries.first(where: { $0.accountID == entry.accountID }),
            last.status == .error, last.text == entry.text, last.detail?.message == entry.detail?.message
        {
            return
        }
        let index: Int = entries.firstIndex { $0.time <= entry.time } ?? entries.count
        entries.insert(entry, at: index)
        let cutoff: Date = now().addingTimeInterval(-Self.retention)
        if let oldest = entries.last, oldest.time < cutoff {
            entries.removeAll { $0.time < cutoff }
            expanded = expanded.filter { id in entries.contains { $0.id == id } }
            store.replace(with: entries.reversed())
        } else {
            store.append(entry)
        }
    }

    /// Take the subjects out of the rows about lost Undos, here and in the
    /// storage: some may be from inside encrypted mail, and a row does not
    /// say which. What the rows say besides stays.
    func forgetLostUndoSubjects() async {
        // Rows the launch has not read yet are in the storage only.
        await load()
        let cleared: [ActivityEntry] = entries.map { entry in
            guard let detail = entry.detail, !detail.message.isEmpty, ActivityReport.isLostUndo(entry) else {
                return entry
            }
            return ActivityEntry(
                id: entry.id, time: entry.time, accountID: entry.accountID, accountName: entry.accountName,
                status: entry.status, text: entry.text, result: entry.result,
                detail: ActivityErrorDetail(host: detail.host, message: "", fixable: detail.fixable))
        }
        if cleared != entries {
            entries = cleared
            store.replace(with: cleared.reversed())
        }
    }

    /// Show an error row with its details open, under the Errors filter and
    /// without a filter for another account.
    ///
    /// - Parameter entry: The row.
    func showError(_ entry: ActivityEntry) {
        filter = .errors
        if accountFilter != entry.accountID {
            accountFilter = nil
        }
        expanded.insert(entry.id)
    }

    /// Development snapshots only: show exactly these entries (not stored).
    ///
    /// - Parameter entries: The entries, any order.
    func showForSnapshot(_ entries: [ActivityEntry]) {
        self.entries = entries.sorted { $0.time > $1.time }
        expanded = []
    }

    /// Whether the RUNNING section shows (All and Running).
    public var showsRunning: Bool {
        switch filter {
        case .all, .running:
            return true
        case .errors:
            return false
        }
    }

    /// Whether the log shows (All and Errors).
    public var showsLog: Bool {
        switch filter {
        case .all, .errors:
            return true
        case .running:
            return false
        }
    }

    /// Entries of the selected account (all without an account filter).
    private var accountEntries: [ActivityEntry] {
        guard let accountFilter else {
            return entries
        }
        return entries.filter { $0.accountID == accountFilter }
    }

    /// The operations the RUNNING section shows: those of the selected
    /// account, all without an account filter.
    ///
    /// - Parameter operations: What is running.
    /// - Returns: The rows. Like the log, an account's own list leaves out
    ///   work that belongs to no account.
    public func visibleOperations(_ operations: [ActivityOperation]) -> [ActivityOperation] {
        guard let accountFilter else {
            return operations
        }
        return operations.filter { $0.accountID == accountFilter }
    }

    /// Errors of the selected account, for the "Errors" segment's count.
    public var errorCount: Int {
        accountEntries.filter { $0.status == .error }.count
    }

    /// The visible days of the log under the current filters.
    ///
    /// - Parameters:
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale for the month names.
    /// - Returns: The sections; empty under Running.
    public func sections(calendar: Calendar = .current, locale: Locale = .current) -> [ActivitySection] {
        switch filter {
        case .all:
            return ActivityFormat.sections(accountEntries, kind: .log, now: now(), calendar: calendar, locale: locale)
        case .errors:
            return ActivityFormat.sections(
                accountEntries.filter { $0.status == .error }, kind: .errors, now: now(), calendar: calendar,
                locale: locale)
        case .running:
            return []
        }
    }

    /// The header for an empty log ("LOG · TODAY" or "ERRORS · TODAY").
    ///
    /// - Parameters:
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale.
    /// - Returns: The header.
    public func emptyTitle(calendar: Calendar = .current, locale: Locale = .current) -> String {
        let kind: ActivityLogKind
        switch filter {
        case .all, .running:
            kind = .log
        case .errors:
            kind = .errors
        }
        return ActivityFormat.dayTitle(kind, day: now(), now: now(), calendar: calendar, locale: locale)
    }

    /// Plain text of what the window shows under the current filters, for
    /// Copy log and Export log…. An error's details are in it whether or not
    /// its row is open.
    ///
    /// - Parameters:
    ///   - operations: What is running; the filters apply to it too.
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale.
    /// - Returns: The text.
    public func visibleText(
        operations: [ActivityOperation], calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        ActivityFormat.plainText(
            operations: showsRunning ? visibleOperations(operations) : nil, sections: sections(calendar: calendar, locale: locale),
            calendar: calendar, locale: locale)
    }

    /// Whether the window shows a running operation or an entry under the current filters.
    ///
    /// - Parameter operations: What is running.
    /// - Returns: `false` when there is nothing to report.
    public func showsAnything(operations: [ActivityOperation]) -> Bool {
        (showsRunning && !visibleOperations(operations).isEmpty) || !sections().isEmpty
    }

    /// What the window shows under the current filters, for a bug report:
    /// without addresses, servers and other names (`ActivityReport`).
    ///
    /// - Parameters:
    ///   - operations: What is running; the filters apply to it too.
    ///   - accountIDs: The accounts in the sidebar's order.
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale.
    /// - Returns: The text; empty when nothing is shown.
    public func reportText(
        operations: [ActivityOperation], accountIDs: [Int64], calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        ActivityReport.text(
            operations: showsRunning ? visibleOperations(operations) : [],
            entries: sections(calendar: calendar, locale: locale).flatMap(\.entries), accountIDs: accountIDs, now: now(),
            calendar: calendar, locale: locale)
    }

    /// Whether an error row's details are open.
    ///
    /// - Parameter id: The entry.
    /// - Returns: `true` when open.
    public func isExpanded(_ id: UUID) -> Bool {
        expanded.contains(id)
    }

    /// Open or close an error row's details (rows without details do nothing).
    ///
    /// - Parameter id: The entry.
    public func toggleDetails(_ id: UUID) {
        guard entries.contains(where: { $0.id == id && $0.detail != nil }) else {
            return
        }
        if expanded.contains(id) {
            expanded.remove(id)
        } else {
            expanded.insert(id)
        }
    }
}
