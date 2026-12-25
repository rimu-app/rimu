import CoreGraphics
import Foundation
import RimuCore

/// What the sidebar's mailbox menu does to all the mail of a row: "Mark All
/// as Read", with its toast and its undo, and "Empty Trash…" (see
/// `AppModel+Deletion`). It works offline: the core queues
/// it and tells the server later.
extension AppModel {
    // MARK: What a row stands for

    /// The mail that a menu of the sidebar acts on.
    ///
    /// - Parameter target: What the menu is for.
    /// - Returns: The mail, or `nil` for a row that lists none (an account,
    ///   a header) or is gone, and for the rows of the message list.
    func mailboxScope(of target: RowMenuTarget) -> MailboxScope? {
        switch target {
        case .smartMailbox(let kind):
            return .smart(kind)
        case .folder(.folder(_, let mailboxID)), .folder(.role(_, let mailboxID)):
            return sidebar.mailbox(id: mailboxID).map { .mailboxes([$0.id]) }
        case .folder(.labelGroup(let accountID, let path)):
            let ids: [Int64] = sidebar.labelGroupMailboxIDs(accountID: accountID, path: path)
            return ids.isEmpty ? nil : .mailboxes(ids)
        case .folder(.folderList), .folder(.account), .conversation, .child, .selection, .outgoing, .savedSearch:
            return nil
        }
    }

    /// The mail the mailbox tab's list shows, for the palette.
    var shownMailboxScope: MailboxScope? {
        switch list.source {
        case .smart(let kind):
            return .smart(kind)
        case .mailbox(let id):
            return .mailboxes([id])
        case .mailboxes(let ids):
            return .mailboxes(ids)
        case .search, .outbox, .none:
            return nil
        }
    }

    /// The accounts whose server hears of a change to some mail.
    ///
    /// - Parameter scope: The mail.
    /// - Returns: The accounts of its mailboxes; all of them for a unified mailbox.
    func accountIDs(of scope: MailboxScope) -> Set<Int64> {
        switch scope {
        case .smart:
            return Set(sidebar.accounts.map(\.id))
        case .mailboxes(let ids):
            return Set(ids.compactMap { sidebar.account(owning: $0)?.id })
        }
    }

    // MARK: Menus

    /// The lines about its mail in a sidebar row's menu.
    ///
    /// - Parameter target: What the menu is for.
    /// - Returns: "Mark All as Read" and, for a Trash, "Empty Trash…"
    ///   (disabled while it is empty); nothing for a row that lists no mail.
    func mailboxMenuEntries(for target: RowMenuTarget) -> [RowMenuEntry] {
        guard let scope = mailboxScope(of: target) else {
            return []
        }
        let markRead: RowMenuEntry = .item(.markAllRead, enabled: true)
        return isTrash(scope) ? [markRead, .item(.emptyTrash, enabled: messageTotal(of: scope) > 0)] : [markRead]
    }

    /// The lines of a unified mailbox's menu.
    ///
    /// - Parameter kind: The mailbox.
    /// - Returns: The lines.
    public func smartMailboxMenuEntries(for kind: SmartMailbox) -> [RowMenuEntry] {
        mailboxMenuEntries(for: .smartMailbox(kind))
    }

    /// A right-click on a unified mailbox: open its menu at the click; the row is not selected.
    ///
    /// - Parameters:
    ///   - kind: The mailbox.
    ///   - point: The click, in the window's coordinates (top-left origin).
    public func openSmartMailboxMenu(_ kind: SmartMailbox, at point: CGPoint) {
        openSidebarMenu(.smartMailbox(kind), entries: smartMailboxMenuEntries(for: kind), at: point)
    }

    /// Open a sidebar row's menu, or close the open one when the row has
    /// none or something else is open over the window.
    ///
    /// - Parameters:
    ///   - target: What the menu is for.
    ///   - entries: Its lines.
    ///   - point: The click, in the window's coordinates (top-left origin).
    func openSidebarMenu(_ target: RowMenuTarget, entries: [RowMenuEntry], at point: CGPoint) {
        guard !palette.isOpen, !tabs.isMenuOpen, movePicker == nil, sortMenu == nil, folderDelete == nil,
            deletionRequest(inMessageWindow: nil) == nil, !entries.isEmpty
        else {
            rowMenu = nil
            return
        }
        rowMenu = RowMenuState(target: target, entries: entries, point: point, highlighted: nil)
    }

    /// The palette's entries for the shown mailbox.
    ///
    /// - Returns: "Mark All as Read" and, for a Trash, "Empty Trash…"; nothing while no mailbox is shown.
    func mailboxPaletteEntries() -> [PaletteEntry] {
        guard let scope = shownMailboxScope else {
            return []
        }
        var entries: [PaletteEntry] = [
            PaletteEntry(
                id: "mailbox.markAllRead", title: MailboxActionText.markAllRead, icon: MailCommand.markRead.icon, shortcut: nil,
                section: .actions, action: .markAllRead(scope), disabledReason: nil)
        ]
        if isTrash(scope) {
            entries.append(
                PaletteEntry(
                    id: "mailbox.emptyTrash", title: DeletionText.emptyTrash, icon: .trash, shortcut: nil, section: .actions,
                    action: .emptyTrash(scope), disabledReason: messageTotal(of: scope) > 0 ? nil : "The list is empty"))
        }
        return entries
    }

    // MARK: Mark all as read

    /// Mark everything unread in some mail read, as one batch: the toast
    /// says how many messages ("Marked 24 as read") and offers Undo, and the
    /// counts, the list and the open conversations are read again. Nothing
    /// happens when nothing was unread; a failure shows the usual notice.
    ///
    /// - Parameter scope: The mail.
    public func markAllRead(in scope: MailboxScope) async {
        let service: MailService = self.service
        let accountIDs: Set<Int64> = accountIDs(of: scope)
        let started: ContinuousClock.Instant = ContinuousClock.now
        let batch: BatchInfo
        do {
            batch = try await Background.run {
                switch scope {
                case .smart(let kind):
                    return try service.markSmartMailboxRead(kind: kind)
                case .mailboxes(let ids):
                    return try service.markMailboxesRead(mailboxIds: ids)
                }
            }
        } catch {
            notice = "\(MailboxActionText.markAllRead) failed: \(ErrorText.describe(error))"
            return
        }
        guard let id = batch.id else {
            // Everything was read.
            runningTurn?.arrive()
            return
        }
        let label: String = BulkAction.markRead.label(count: Int(batch.messages))
        undo.present(
            UndoOffer(
                kind: .markedAllRead(batchID: id, accountIDs: accountIDs), label: label,
                accountID: accountIDs.count == 1 ? accountIDs.first : nil))
        await batchQueued(label, accountIDs: accountIDs, duration: ContinuousClock.now - started)
        runningTurn?.arrive()
    }

    // MARK: Batches

    /// After a batch was queued: log it in Activity, send it once the undo
    /// window has passed and read the counts, the list and the open
    /// conversations again.
    ///
    /// - Parameters:
    ///   - label: What was done, as the toast says it.
    ///   - accountIDs: The accounts it is in.
    ///   - duration: How long the call took.
    func batchQueued(_ label: String, accountIDs: Set<Int64>, duration: Duration) async {
        let accountID: Int64? = accountIDs.count == 1 ? accountIDs.first : nil
        activity.record(
            ActivityEntry(
                time: Date(), accountID: accountID, accountName: accountID.flatMap { accountName($0) }, status: .done,
                text: label, result: ActivityFormat.actionDuration(duration), detail: nil))
        scheduleActions(of: accountIDs)
        await refreshAfterChange()
    }

    /// Deliver the queued actions of some accounts once the undo window has passed.
    ///
    /// - Parameter accountIDs: The accounts.
    private func scheduleActions(of accountIDs: Set<Int64>) {
        for accountID in accountIDs {
            delivery.schedule(.actions(accountID: accountID), after: DeliveryCoordinator.actionDelay)
        }
    }

    /// Take a batch back that has no time limit. What the server has already
    /// is reversed there by the next delivery.
    ///
    /// - Parameters:
    ///   - batchID: The batch.
    ///   - accountIDs: The accounts it is in.
    /// - Returns: What became of it: `.failed` when an error changed
    ///   nothing, `.refused` when some or all of it came too late.
    func undoBatch(_ batchID: Int64, accountIDs: Set<Int64>) async -> UndoOutcome {
        let service: MailService = self.service
        let answer: TimedUndoAnswer
        do {
            answer = .batch(try await Background.run { try service.undoBatch(batchId: batchID) })
        } catch {
            answer = .failed(ErrorText.describe(error))
        }
        return await showBatchUndone(answer, accountIDs: accountIDs)
    }

    /// Show what came back of a batch; a notice says when it was too late for some of it.
    ///
    /// - Parameters:
    ///   - answer: What the core said.
    ///   - accountIDs: The accounts it is in.
    ///   - messageID: The row to open again when it is back in the list.
    ///   - choice: `UserChoices.inList` when Undo was asked for: the row is
    ///     left alone when something else was chosen in the list since.
    /// - Returns: What became of it: `.failed` when an error changed
    ///   nothing, `.refused` when some or all of it came too late.
    func showBatchUndone(
        _ answer: TimedUndoAnswer, accountIDs: Set<Int64>, reselecting messageID: UInt64? = nil, since choice: Int? = nil
    ) async -> UndoOutcome {
        let result: BatchUndoResult
        switch answer {
        case .batch(let undone):
            result = undone
        case .failed(let reason):
            notice = "Undo failed: \(reason)"
            return .failed
        case .cancelled, .reopened, .draft, .notAsked:
            return .failed
        }
        guard result.undone > 0 else {
            notice = Self.tooLateToUndo
            return .refused
        }
        scheduleActions(of: accountIDs)
        await refreshAfterChange()
        var opening: CursorMove = .nothing
        if let messageID, choice == choices.inList, list.rows.contains(where: { $0.id == messageID }) {
            opening = beginShow(messageID, markRead: false, isChoice: false)
        }
        if result.tooLate == 0 {
            undoArrived()
        } else {
            // Opening the row took the last notice away.
            notice = Self.tooLateToUndo
        }
        await finish(opening)
        return result.tooLate == 0 ? .takenBack : .refused
    }
}
