import AppKit
import Foundation
import Observation
import ShideCore

/// A request from the model to move keyboard focus; the view carries it out.
public enum FocusRequest: Equatable, Sendable {
    /// Put the cursor in the search field.
    case search
    /// Leave the search field and return focus to the message list.
    case list
}

/// The main window's state and the actions on it.
///
/// Owns the sidebar, list, reader, undo and sync models and coordinates them:
/// selecting a mailbox loads its rows, opening a row renders it and marks it
/// read, actions update the rows and offer undo. Every bridge call runs off
/// the main thread through `Background.run`.
@MainActor
@Observable
public final class AppModel {
    /// Debounce between typing and searching.
    public static let defaultSearchDebounce: Duration = .milliseconds(120)
    /// Time between scheduled sync rounds.
    public static let syncInterval: Duration = .seconds(300)
    /// Tooltip and notice for a message the core has no mailbox for (actions need one).
    public static let noMailboxForActions: String = "This message has no mailbox to act on."
    /// Tooltip and notice for forwarding.
    public static let forwardNotBuilt: String = "Forward is not built yet."
    /// Wait after a send before syncing, so the core's undo window has passed.
    public static let defaultSendSyncDelay: Duration = .seconds(6)

    /// Accounts and mailboxes.
    public let sidebar: SidebarModel
    /// The message list.
    public let list: MessageListModel
    /// The reading pane.
    public let reader: ReaderModel
    /// The undo offer.
    public let undo: UndoModel
    /// Sync rounds and the status line.
    public let sync: SyncCoordinator
    /// Open compose drafts and their window requests.
    public let compose: ComposeCenter
    /// The outbox summary.
    public let outbox: OutboxModel

    /// The search field's text.
    public private(set) var searchText: String = ""
    /// A short transient message (an action failed, undo came too late).
    public internal(set) var notice: String?
    /// The attachment file Quick Look shows; `nil` when the panel is closed.
    public var quickLookURL: URL?
    /// A pending focus move for the view; cleared by `focusRequestHandled()`.
    public private(set) var focusRequest: FocusRequest?

    /// The mail core.
    @ObservationIgnored let service: MailService
    /// Debounce before a typed query runs.
    @ObservationIgnored private let searchDebounce: Duration
    /// The pending debounced search; exposed so tests can await it.
    @ObservationIgnored public private(set) var searchTask: Task<Void, Never>?
    /// The sidebar row to return to when the search is cleared.
    @ObservationIgnored private var selectionBeforeSearch: SidebarSelection?
    /// Wait after a send before the sync that sends it.
    @ObservationIgnored let sendSyncDelay: Duration
    /// Debounce of compose previews (tests set it to zero).
    @ObservationIgnored let previewDebounce: Duration
    /// Debounce of recipient suggestions.
    @ObservationIgnored let suggestionDebounce: Duration
    /// Where attachments are written for Quick Look and Open.
    @ObservationIgnored let attachmentSession: AttachmentSession
    /// Opens a file with its default app (injected for tests).
    @ObservationIgnored let openFile: @MainActor (URL) -> Void
    /// The pending post-send sync; exposed so tests can await it.
    @ObservationIgnored public internal(set) var sendFollowUpTask: Task<Void, Never>?

    /// Create the model.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - passwords: Password lookup for sync.
    ///   - pageSize: Rows per list window.
    ///   - searchDebounce: Delay between typing and searching.
    ///   - undo: The undo model (tests inject a fast clock).
    ///   - sendSyncDelay: Wait after a send before syncing it out.
    ///   - previewDebounce: Debounce of compose previews.
    ///   - suggestionDebounce: Debounce of recipient suggestions.
    ///   - attachmentSession: Where attachments are written for Quick Look and Open.
    ///   - openFile: Opens a file with its default app.
    public init(
        service: MailService,
        passwords: PasswordStore,
        pageSize: UInt32 = MessageListModel.defaultPageSize,
        searchDebounce: Duration = AppModel.defaultSearchDebounce,
        undo: UndoModel = UndoModel(),
        sendSyncDelay: Duration = AppModel.defaultSendSyncDelay,
        previewDebounce: Duration = ComposeModel.defaultPreviewDebounce,
        suggestionDebounce: Duration = RecipientSuggester.defaultDebounce,
        attachmentSession: AttachmentSession = .shared,
        openFile: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.suggestionDebounce = suggestionDebounce
        self.attachmentSession = attachmentSession
        self.openFile = openFile
        self.service = service
        self.searchDebounce = searchDebounce
        self.sendSyncDelay = sendSyncDelay
        self.previewDebounce = previewDebounce
        self.compose = ComposeCenter()
        self.outbox = OutboxModel(service: service)
        self.sidebar = SidebarModel(service: service)
        self.list = MessageListModel(service: service, pageSize: pageSize)
        self.reader = ReaderModel(service: service)
        self.undo = undo
        self.sync = SyncCoordinator(service: service, passwords: passwords)
    }

    // MARK: Lifecycle

    /// Load the sidebar and the default selection (All inboxes).
    public func loadInitialState() async {
        await sidebar.load()
        if let selection = sidebar.defaultSelection {
            await select(selection)
        }
        await outbox.refresh(accounts: sidebar.accounts)
    }

    /// Load the initial state, sync once, and sync again every five minutes.
    public func start() async {
        await loadInitialState()
        sync.startSchedule(every: Self.syncInterval) { [weak self] in
            await self?.syncNow()
        }
        await syncNow()
    }

    /// Sync every account now, then refresh the sidebar and the list.
    public func syncNow() async {
        guard await sync.syncAll(accounts: sidebar.accounts) else {
            return
        }
        await refreshAfterChange()
        await outbox.refresh(accounts: sidebar.accounts)
    }

    // MARK: Navigation

    /// Show a sidebar row: clears the search, loads the first window and closes the reader.
    ///
    /// - Parameter selection: The row (smart mailbox, account inbox or folder).
    public func select(_ selection: SidebarSelection) async {
        searchTask?.cancel()
        searchText = ""
        selectionBeforeSearch = nil
        sidebar.select(selection)
        reader.clear()
        await list.show(sidebar.source(for: selection))
    }

    /// Show one mailbox (a folder, or any mailbox by id).
    ///
    /// - Parameter id: The mailbox.
    public func selectMailbox(_ id: Int64) async {
        await select(.mailbox(id: id))
    }

    /// Open a message: select it, render it and mark it read (in a mailbox).
    ///
    /// - Parameter id: The message, or `nil` to close the reader.
    public func open(_ id: UInt64?) async {
        await show(id, markRead: true)
    }

    /// Called when a row scrolled into view; loads the next window near the end.
    ///
    /// - Parameter id: The visible row.
    public func rowAppeared(_ id: UInt64) async {
        await list.loadMoreIfNeeded(near: id)
    }

    // MARK: Search

    /// Update the search text and run the search after the debounce.
    ///
    /// Empty text returns to the mailbox shown before the search.
    ///
    /// - Parameter text: The field's new text.
    public func updateSearch(_ text: String) {
        guard text != searchText else {
            return
        }
        searchText = text
        searchTask?.cancel()
        let debounce: Duration = searchDebounce
        searchTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: debounce)
            } catch {
                return
            }
            await self?.applySearch(text)
        }
    }

    /// Clear the search immediately and return to the mailbox.
    public func clearSearch() async {
        searchTask?.cancel()
        searchText = ""
        await applySearch("")
        focusRequest = .list
    }

    /// Show results for a query, or the mailbox again for an empty one.
    ///
    /// - Parameter text: The query.
    func applySearch(_ text: String) async {
        let query: String = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            guard list.isSearch else {
                return
            }
            let selection: SidebarSelection? = selectionBeforeSearch ?? sidebar.defaultSelection
            selectionBeforeSearch = nil
            if let selection {
                await select(selection)
            } else {
                reader.clear()
                await list.show(.none)
            }
            return
        }
        if !list.isSearch {
            selectionBeforeSearch = sidebar.selection
        }
        sidebar.select(nil)
        reader.clear()
        await list.show(.search(query: query))
    }

    // MARK: Commands

    /// Carry out a command.
    ///
    /// - Parameter command: The command.
    public func perform(_ command: MailCommand) async {
        if Self.actsThroughMailbox(command), let row = list.selectedRow, row.mailboxId == nil {
            notice = Self.noMailboxForActions
            return
        }
        switch command {
        case .next:
            await step(by: 1)
        case .previous:
            await step(by: -1)
        case .archive:
            await move(label: "Archived") { service, mailbox, message in
                try service.archive(mailboxId: mailbox, messageId: message)
            }
        case .trash:
            await move(label: "Moved to Trash") { service, mailbox, message in
                try service.trash(mailboxId: mailbox, messageId: message)
            }
        case .toggleStar:
            guard let row = list.selectedRow else { return }
            let starred: Bool = !row.isStarred
            await setFlag(label: starred ? "Starred" : "Unstarred", change: { $0.isStarred = starred }) {
                service, mailbox, message in
                try service.setStarred(mailboxId: mailbox, messageId: message, starred: starred)
            }
        case .markUnread:
            await setFlag(label: "Marked unread", change: { $0.isRead = false }) { service, mailbox, message in
                try service.setRead(mailboxId: mailbox, messageId: message, read: false)
            }
        case .markRead:
            await setFlag(label: "Marked read", change: { $0.isRead = true }) { service, mailbox, message in
                try service.setRead(mailboxId: mailbox, messageId: message, read: true)
            }
        case .focusSearch:
            focusRequest = .search
        case .clearSearch:
            await clearSearch()
        case .undo:
            await undoLast()
        case .sync:
            await syncNow()
        case .compose:
            composeNew()
        case .reply:
            await reply(all: false)
        case .replyAll:
            await reply(all: true)
        case .forward:
            notice = Self.forwardNotBuilt
        }
    }

    /// Whether a command changes the open message through its mailbox.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` for archive, trash and flag changes.
    static func actsThroughMailbox(_ command: MailCommand) -> Bool {
        switch command {
        case .archive, .trash, .toggleStar, .markUnread, .markRead:
            return true
        case .next, .previous, .focusSearch, .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward:
            return false
        }
    }

    /// Whether a command can run now (for menus and buttons).
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` when it would do something.
    public func canPerform(_ command: MailCommand) -> Bool {
        switch command {
        case .archive, .trash, .toggleStar, .markUnread, .markRead:
            return list.selectedRow?.mailboxId != nil
        case .next, .previous:
            return !list.rows.isEmpty
        case .focusSearch:
            return true
        case .clearSearch:
            return !searchText.isEmpty || list.isSearch
        case .undo:
            return undo.offer != nil
        case .sync:
            return !sync.isSyncing && sidebar.accounts.contains(where: \.canSync)
        case .compose:
            return !sidebar.accounts.isEmpty
        case .reply, .replyAll:
            return list.selectedRow != nil
        case .forward:
            return false
        }
    }

    /// Tell the model the view has applied `focusRequest`.
    public func focusRequestHandled() {
        focusRequest = nil
    }

    /// Hide the notice.
    public func dismissNotice() {
        notice = nil
    }

    // MARK: Private

    /// Select and render a message, optionally marking it read.
    ///
    /// - Parameters:
    ///   - id: The message, or `nil` to close the reader.
    ///   - markRead: Whether to mark an unread message read (only in a mailbox).
    func show(_ id: UInt64?, markRead: Bool) async {
        list.select(id)
        guard let id, let row = list.selectedRow else {
            reader.clear()
            return
        }
        notice = nil
        // The core changes flags through a mailbox; rows without one stay as they are.
        let shouldMarkRead: Bool = markRead && !row.isRead && row.mailboxId != nil
        if shouldMarkRead {
            list.update(id) { $0.isRead = true }
        }
        await reader.show(list.selectedRow ?? row)
        if shouldMarkRead, let mailbox = row.mailboxId {
            await markReadQuietly(mailbox: mailbox, message: id)
        }
        await list.loadMoreIfNeeded(near: id)
    }

    /// Mark a message read in the core without an undo offer; reverts the row on failure.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox it is viewed in.
    ///   - message: The message.
    private func markReadQuietly(mailbox: Int64, message: UInt64) async {
        let service: MailService = self.service
        do {
            _ = try await Background.run { try service.setRead(mailboxId: mailbox, messageId: message, read: true) }
            await sidebar.load()
        } catch {
            list.update(message) { $0.isRead = false }
            notice = "Could not mark as read: \(ErrorText.describe(error))"
        }
    }

    /// Move the selection by `delta` rows and open the new row.
    ///
    /// - Parameter delta: Steps; positive moves down.
    private func step(by delta: Int) async {
        guard let target = list.neighbour(by: delta), target != list.selectedID else {
            return
        }
        await open(target)
    }

    /// Run a move action (archive, trash) on the open message, through the
    /// row's own mailbox. The row leaves the list in mailboxes and in search
    /// results alike, and the next row opens.
    ///
    /// - Parameters:
    ///   - label: The undo bar label.
    ///   - action: The bridge call; receives the service, mailbox and message ids.
    private func move(
        label: String,
        action: @escaping @Sendable (MailService, Int64, UInt64) throws -> Int64
    ) async {
        guard let row = list.selectedRow, let mailbox = row.mailboxId else {
            return
        }
        let service: MailService = self.service
        let id: UInt64 = row.id
        do {
            let actionID: Int64 = try await Background.run { try action(service, mailbox, id) }
            let next: UInt64? = list.remove(id)
            undo.present(UndoOffer(kind: .move(actionID: actionID, messageID: id), label: label))
            await show(next, markRead: true)
            await sidebar.load()
        } catch {
            notice = "\(label) failed: \(ErrorText.describe(error))"
        }
    }

    /// Run a flag action on the open message and update its row.
    ///
    /// - Parameters:
    ///   - label: The undo bar label.
    ///   - change: The local change to the row.
    ///   - action: The bridge call; returns the action id or `nil` when nothing changed.
    private func setFlag(
        label: String,
        change: @escaping (inout MessageRow) -> Void,
        action: @escaping @Sendable (MailService, Int64, UInt64) throws -> Int64?
    ) async {
        guard let row = list.selectedRow, let mailbox = row.mailboxId else {
            return
        }
        let service: MailService = self.service
        let id: UInt64 = row.id
        do {
            let actionID: Int64? = try await Background.run { try action(service, mailbox, id) }
            list.update(id, change)
            if let updated = list.selectedRow {
                reader.refresh(updated)
            }
            if let actionID {
                undo.present(UndoOffer(kind: .flag(actionID: actionID, messageID: id), label: label))
            }
            await sidebar.load()
        } catch {
            notice = "\(label) failed: \(ErrorText.describe(error))"
        }
    }

    /// Undo the offered action: a move or flag through the core's action
    /// queue (then reload and reselect the message), a send by cancelling it.
    private func undoLast() async {
        guard let offer = undo.take() else {
            return
        }
        switch offer.kind {
        case .move(let actionID, let messageID):
            await undoAction(actionID, messageID: messageID, reselect: true)
        case .flag(let actionID, let messageID):
            await undoAction(actionID, messageID: messageID, reselect: false)
        case .send(let outboxID, let draftID):
            await undoSend(outboxID: outboxID, draftID: draftID)
        }
    }

    /// Undo a queued move or flag change.
    ///
    /// - Parameters:
    ///   - actionID: The core's action id.
    ///   - messageID: The message it changed.
    ///   - reselect: Whether to open the message again (it came back to the list).
    private func undoAction(_ actionID: Int64, messageID: UInt64, reselect: Bool) async {
        let service: MailService = self.service
        do {
            let undone: Bool = try await Background.run { try service.undo(actionId: actionID) }
            guard undone else {
                notice = "Too late to undo: the change already reached the server."
                return
            }
            await refreshAfterChange()
            guard list.rows.contains(where: { $0.id == messageID }) else {
                return
            }
            if reselect {
                await show(messageID, markRead: false)
            } else if list.selectedID == messageID, let row = list.selectedRow {
                reader.refresh(row)
            }
        } catch {
            notice = "Undo failed: \(ErrorText.describe(error))"
        }
    }

    /// Reload the sidebar counts and the visible list, keeping the selection.
    func refreshAfterChange() async {
        await sidebar.load()
        await list.reload()
        if let row = list.selectedRow {
            reader.refresh(row)
        } else if reader.state.row != nil {
            reader.clear()
        }
    }
}
