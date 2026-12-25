import CoreGraphics
import Foundation
import RimuCore

/// The open Snooze menu: the conversations it is for and where it shows.
public struct SnoozePickerState: Equatable, Sendable {
    /// Where the menu hangs.
    public enum Place: Equatable, Sendable {
        /// Under the reading pane's Snooze button.
        case toolbar
        /// At a point of the window (the right-click menu's place).
        case point(CGPoint)
        /// At the top of the window, centred (the key, with no button on screen).
        case window
    }

    /// The conversations to snooze.
    public let rows: [MessageRow]
    /// Where the menu hangs.
    public let place: Place
    /// The time the presets were worked out at.
    public let now: Date
    /// Whether it opens at "Pick Date and Time…" (snapshots).
    public var opensAtPick: Bool = false
    /// Where the menu was opened: the time chosen in it acts on that place.
    var given: CommandPlace?
}

/// "Snooze" and "Unsnooze": one command (`MailCommand.snooze`) that hides
/// Inbox conversations until a chosen time, on this Mac only, and reads
/// "Unsnooze" for conversations that are snoozed (Figma "32 · Snooze and
/// send later").
extension AppModel {
    /// What the Snooze command would do now and whether it can run: on the
    /// selection when several conversations are selected, else on the open one.
    public var snoozeState: (action: SnoozeAction, enabled: Bool) {
        let rows: [MessageRow] = bulkTargets ?? actionRow.map { [$0] } ?? []
        return SnoozeAction.resolve(rows: rows, in: sidebar.sections)
    }

    /// The Snooze command's title now: "Snooze", or "Unsnooze" for snoozed conversations.
    public var snoozeTitle: String {
        snoozeState.action.title
    }

    /// Why the Snooze command cannot run now, or `nil` when it can.
    var snoozeUnavailableReason: String? {
        guard bulkTargets != nil || actionRow != nil else {
            return "Open a message first"
        }
        return snoozeState.enabled ? nil : SnoozeAction.onlyInInbox
    }

    /// Carry out `MailCommand.snooze`: open the Snooze menu for the
    /// selection or the open conversation (under the reading pane's button
    /// when it is on screen), or bring snoozed conversations back at once.
    ///
    /// - Parameter target: What the command acts on.
    func performSnooze(on target: CommandTarget) async {
        await performSnooze(on: target.rows, place: snoozeMenuPlace(for: target), in: target.place)
    }

    /// Where the Snooze menu goes for a command.
    ///
    /// - Parameter target: What the command acts on.
    /// - Returns: Under the toolbar's button for the open conversation, when that shows.
    private func snoozeMenuPlace(for target: CommandTarget) -> SnoozePickerState.Place {
        let isOpenRow: Bool = target.selection == nil && target.place.tab == nil
        return isOpenRow && snoozeButtonFrame != nil ? .toolbar : .window
    }

    /// Open the Snooze menu for a command at once.
    ///
    /// - Parameter target: What the command acts on.
    /// - Returns: Whether it is open: not where Snooze is disabled or brings
    ///   the conversations back instead.
    func openSnoozePicker(on target: CommandTarget) -> Bool {
        let state: (action: SnoozeAction, enabled: Bool) = SnoozeAction.resolve(rows: target.rows, in: sidebar.sections)
        guard state.enabled, state.action == .snooze, isOpen(target.place.window), question(in: mainWindow) == nil else {
            return false
        }
        snoozePicker = SnoozePickerState(
            rows: target.rows, place: target.selection == nil ? snoozeMenuPlace(for: target) : .window,
            now: environment.now(), given: target.place)
        return true
    }

    /// Snooze or unsnooze some conversations: the menu opens for the first,
    /// the second happens at once. Nothing happens where the command is disabled.
    ///
    /// - Parameters:
    ///   - rows: The conversations.
    ///   - place: Where the menu shows.
    ///   - given: Where the command was given.
    func performSnooze(on rows: [MessageRow], place: SnoozePickerState.Place, in given: CommandPlace) async {
        let state: (action: SnoozeAction, enabled: Bool) = SnoozeAction.resolve(rows: rows, in: sidebar.sections)
        guard state.enabled else {
            return
        }
        switch state.action {
        case .snooze:
            guard isOpen(given.window) else {
                return
            }
            snoozePicker = SnoozePickerState(rows: rows, place: place, now: environment.now(), given: given)
        case .unsnooze:
            await unsnooze(rows, in: given)
        }
    }

    /// Snooze the selection or the open conversation until a time chosen in
    /// the menu bar's Snooze submenu, once what was given before it is over.
    ///
    /// - Parameter date: When they return.
    /// - Returns: The task.
    @discardableResult
    func startSnoozing(until date: Date) -> Task<Void, Never> {
        guard menuAccepts(.snooze) else {
            return Task {}
        }
        return startInOrder(as: .snooze) { [self] order, turn in
            let target: CommandTarget = commandTarget()
            return startChanging(.rows(Set(target.rows.map(\.id))), in: order, as: turn) {
                await self.snoozeTargets(until: date, on: target)
            }
        }
    }

    /// Carry out `startSnoozing`.
    ///
    /// - Parameters:
    ///   - date: When they return.
    ///   - target: What the command acts on.
    func snoozeTargets(until date: Date, on target: CommandTarget) async {
        let rows: [MessageRow] = target.rows
        let state: (action: SnoozeAction, enabled: Bool) = SnoozeAction.resolve(rows: rows, in: sidebar.sections)
        guard state.enabled, state.action == .snooze else {
            return
        }
        await changing(.rows(Set(rows.map(\.id)))) { await snooze(rows, until: date, in: target.place) }
    }

    /// Open "Pick Date and Time…" for the selection or the open
    /// conversation (the menu bar's Snooze submenu).
    ///
    /// - Returns: The task.
    @discardableResult
    func startPickingSnoozeTime() -> Task<Void, Never> {
        guard menuAccepts(.snooze) else {
            return Task {}
        }
        return startInOrder(as: .snooze) { [self] order, turn in
            let target: CommandTarget = commandTarget()
            // The keys after it are the menu's: nothing waits for it.
            return startChanging(.rows(Set(target.rows.map(\.id))), in: order, as: turn) {
                await self.performSnooze(on: target)
                self.snoozePicker?.opensAtPick = true
            }
        }
    }

    /// Close the Snooze menu without snoozing.
    public func closeSnoozePicker() {
        snoozePicker = nil
    }

    /// A time was chosen in the Snooze menu: snooze its conversations.
    ///
    /// - Parameter date: When they return.
    /// - Returns: The task.
    @discardableResult
    func startChosenSnooze(until date: Date) -> Task<Void, Never> {
        guard let picker = snoozePicker, acceptsClick(in: mainWindow) else {
            return Task {}
        }
        snoozePicker = nil
        return startChanging(.rows(Set(picker.rows.map(\.id)))) {
            await self.snooze(picker.rows, until: date, in: picker.given?.now)
        }
    }

    /// Carry out `startChosenSnooze`.
    ///
    /// - Parameter date: When they return.
    public func chooseSnooze(until date: Date) async {
        await startChosenSnooze(until: date).value
    }

    /// Hide conversations until a time and offer Undo ("Snoozed until …").
    ///
    /// - Parameters:
    ///   - rows: The conversations.
    ///   - date: When they return.
    ///   - given: Where the command was given; `nil` for here and now.
    func snooze(_ rows: [MessageRow], until date: Date, in given: CommandPlace? = nil) async {
        let service: MailService = self.service
        let place: CommandPlace = given ?? commandPlace(for: rows)
        let until: Int64 = Int64(date.timeIntervalSince1970.rounded(.up))
        var done: [MessageRow] = []
        var failure: String?
        for row in rows {
            let threadID: Int64 = row.threadId
            do {
                try await Background.run { try service.snoozeThread(threadId: threadID, until: until) }
                done.append(row)
            } catch {
                failure = failure ?? ErrorText.describe(error)
            }
        }
        if let failure {
            notice = "Snooze failed: \(failure)"
        }
        guard !done.isEmpty else {
            return
        }
        undo.present(
            UndoOffer(
                kind: .snooze(threadIDs: done.map(\.threadId)),
                label: SnoozeText.snoozed(count: done.count, until: date, now: environment.now())))
        await leaveList(done, among: rows, in: place)
        await armDueTimer()
    }

    /// Bring snoozed conversations back to the Inbox at once and offer Undo ("Moved back to Inbox").
    ///
    /// - Parameters:
    ///   - rows: The conversations.
    ///   - place: Where the command was given.
    func unsnooze(_ rows: [MessageRow], in place: CommandPlace) async {
        let service: MailService = self.service
        var done: [MessageRow] = []
        var records: [SnoozeRecord] = []
        var failure: String?
        for row in rows {
            let threadID: Int64 = row.threadId
            do {
                let until: Int64? = try await Background.run { try service.unsnoozeThread(threadId: threadID) }
                done.append(row)
                if let until {
                    records.append(SnoozeRecord(threadID: threadID, until: until))
                }
            } catch {
                failure = failure ?? ErrorText.describe(error)
            }
        }
        if let failure {
            notice = "Unsnooze failed: \(failure)"
        }
        guard !done.isEmpty else {
            return
        }
        if !records.isEmpty {
            undo.present(UndoOffer(kind: .unsnooze(records), label: SnoozeText.unsnoozed(count: done.count)))
        }
        await leaveList(done, among: rows, in: place)
        await armDueTimer()
    }

    /// Take back a snooze: the conversations are in the Inbox again.
    ///
    /// - Parameter threadIDs: The conversations.
    /// - Returns: Whether it was taken back; a notice says why not.
    func undoSnooze(threadIDs: [Int64]) async -> Bool {
        let service: MailService = self.service
        var isBack: Bool = true
        do {
            try await Background.run {
                for threadID in threadIDs {
                    _ = try service.unsnoozeThread(threadId: threadID)
                }
            }
        } catch {
            isBack = false
            notice = "Undo failed: \(ErrorText.describe(error))"
        }
        await refreshAfterChange()
        if isBack {
            undoArrived()
        }
        await armDueTimer()
        return isBack
    }

    /// Take back an "Unsnooze": the conversations are snoozed again until the time they had.
    ///
    /// - Parameter records: The conversations with their times.
    /// - Returns: Whether it was taken back; a notice says why not.
    func undoUnsnooze(_ records: [SnoozeRecord]) async -> Bool {
        let service: MailService = self.service
        var isBack: Bool = true
        do {
            try await Background.run {
                for record in records {
                    try service.snoozeThread(threadId: record.threadID, until: record.until)
                }
            }
        } catch {
            isBack = false
            notice = "Undo failed: \(ErrorText.describe(error))"
        }
        await refreshAfterChange()
        if isBack {
            undoArrived()
        }
        await armDueTimer()
        return isBack
    }

    /// After conversations were snoozed or unsnoozed: the open one gives
    /// way to the next in a list that no longer shows it, the mail tab the
    /// command was given in closes, a selection is cleared, and the list and counts are read again.
    ///
    /// - Parameters:
    ///   - done: The conversations changed.
    ///   - rows: The conversations the command was for.
    ///   - place: Where the command was given.
    private func leaveList(_ done: [MessageRow], among rows: [MessageRow], in place: CommandPlace) async {
        guard isInList(place) else {
            await leaveTab(of: place)
            return
        }
        let isComplete: Bool = done.count == rows.count
        if Set(rows.map(\.id)) == list.multi.ids {
            list.multi.clear()
        }
        if listHidesChanged, done.count == 1, done[0].id == list.selectedID {
            let next: UInt64? = list.remove(done[0].id)
            let opening: CursorMove = beginShow(next, markRead: true, isChoice: false)
            if isComplete {
                runningTurn?.arrive()
            }
            await finish(opening)
            await sidebar.load()
            return
        }
        await refreshAfterChange()
        if isComplete {
            runningTurn?.arrive()
        }
    }

    /// Whether the list on screen drops a conversation whose snooze just
    /// changed: an Inbox (it hides snoozed mail) or Snoozed (it shows nothing else).
    private var listHidesChanged: Bool {
        switch list.source {
        case .smart(let kind):
            switch kind {
            case .allInboxes, .snoozed:
                return true
            case .starred, .drafts, .sent, .archive, .spam, .trash:
                return false
            }
        case .mailbox(let id):
            return sidebar.sections.flatMap(\.mailboxes).first { $0.id == id }?.kind == .inbox
        case .mailboxes, .none, .outbox, .search:
            return false
        }
    }
}
