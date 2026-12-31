import Foundation
import Observation
import RimuCore

/// An action the user can still take back.
public struct UndoOffer: Equatable, Sendable {
    /// The core actions behind an offer.
    public enum Actions: Equatable, Sendable {
        /// One action on one message; undone with `undo(actionId:)`.
        case single(Int64)
        /// The actions of a whole conversation; undone together with `undoAll(actionIds:)`.
        case group([Int64])

        /// The core's ids of all of them.
        var ids: [Int64] {
            switch self {
            case .single(let id):
                return [id]
            case .group(let ids):
                return ids
            }
        }
    }

    /// What was done; decides how it is undone and how the UI restores its state.
    public enum Kind: Equatable, Sendable {
        /// Messages left the mailbox (archive or trash).
        case move(Actions, messageID: UInt64)
        /// A flag changed (star, read state).
        case flag(Actions, messageID: UInt64)
        /// Everything unread in a mailbox was marked read, as one batch of
        /// the core (`undoBatch(batchId:)`), in these accounts.
        case markedAllRead(batchID: Int64, accountIDs: Set<Int64>)
        /// Mail was deleted for good, as one batch of the core in these
        /// accounts; like a send, it can only be taken back until the server
        /// hears of it. `messageID` is the row to open again, if one was deleted.
        case deletedForGood(batchID: Int64, messageID: UInt64?, accountIDs: Set<Int64>)
        /// A message was queued for sending; undone with `outgoingToDraft(outboxId:)`.
        case send(outboxID: Int64)
        /// A sender's always-load rule was removed (Settings › Remote content);
        /// undone by setting it again.
        case remoteSender(address: String)
        /// A sender was blocked or unblocked (a conversation's menu, or
        /// Settings › Rules, where `inSettings` is set and the bar shows in
        /// that window); undone by putting it back as it was.
        case senderBlock(address: String, wasBlocked: Bool, inSettings: Bool)
        /// An unsubscribe email was queued for a list's sender; like a send,
        /// it can only be cancelled within its undo-send window, which also
        /// shows the sender row's "Unsubscribe" link again.
        case unsubscribeEmail(outboxID: Int64, sender: String)
        /// A reply to a calendar invitation was queued; like a send, it can
        /// only be cancelled within its undo-send window, which also puts
        /// back the answer stored before (`previous`) and the card's buttons.
        case inviteAnswer(outboxID: Int64, messageID: UInt64, previous: StoredInviteAnswer?)
        /// Conversations were snoozed; Undo brings them back to the Inbox.
        case snooze(threadIDs: [Int64])
        /// Snoozed conversations were brought back; Undo snoozes them again until their times.
        case unsnooze([SnoozeRecord])
        /// A message was scheduled ("Send Later"); Undo takes it back into a compose window.
        case scheduledSend(outboxID: Int64)
        /// Something was done that cannot be taken back (a one-click
        /// unsubscribe request): the bar says so, without "Undo", and the
        /// offer never enters the history (`UndoModel.announce`).
        case done
        /// Attachments were saved into a folder ("Save All…"): the bar says
        /// so, without "Undo", and offers "Show in Finder" for the files;
        /// like `done` it never enters the history.
        case savedFiles([URL])
        /// Mail was copied to the clipboard ("Copy as Markdown"): the bar says
        /// so and offers nothing; like `done` it never enters the history.
        case copied
        /// A sender address was removed from an account (Settings › Accounts);
        /// undone by bringing it back as it was stored.
        case senderAddress(accountID: Int64, removed: SenderAddressInfo)
        /// A waiting message was taken back to Drafts (Outbox › Cancel);
        /// undone by sending that draft again.
        case outgoingCancelled(draftID: Int64, accountID: Int64)
        /// A draft was discarded (the quick reply's or a compose window's
        /// trash); undone by bringing the same draft back where it was.
        case draftDiscarded(draftID: UUID)
        /// An imported theme was removed (Settings › Appearance); undone by
        /// bringing its file back, and the selection when it was selected.
        case themeRemoved(RemovedTheme)
        /// A mail rule was removed (Settings › Rules); undone by saving it
        /// again with the same content at the same place.
        case ruleRemoved(RemovedRule)
        /// A template was removed in Settings › Templates; undo brings it
        /// back with its files (their copies are kept while it can).
        case templateRemoved(TemplateInfo)
        /// A saved search was removed from the sidebar; undo puts it back in its place.
        case savedSearchRemoved(SavedSearchInfo)
        /// A folder or label was created in the sidebar; undo deletes it.
        case folderCreated(accountID: Int64, mailboxID: Int64, name: String, isLabel: Bool)
        /// A folder or label was renamed (`path` is its path after the
        /// rename); undo gives it its old own name back.
        case folderRenamed(accountID: Int64, mailboxID: Int64, path: String, from: String, to: String)
        /// A folder or label was moved into another one or to the top level; undo moves it back.
        case folderMoved(MovedFolder)
        /// The user's own order of an account's labels was dropped ("Sort A to Z"); undo brings it back.
        case labelsSorted(accountID: Int64, order: LabelOrder)
        /// An empty folder or label was deleted; undo creates it again in the same place.
        case folderDeleted(DeletedFolder)
    }

    /// Distinguishes offers that look alike, so an old timer never hides a new offer.
    public let id: UUID
    /// What was done.
    public let kind: Kind
    /// Short label, e.g. "Archived" or "Sending…".
    public let label: String
    /// The account the action belongs to, if any (removing it drops the offer).
    public let accountID: Int64?

    /// Create an offer.
    ///
    /// - Parameters:
    ///   - kind: What was done.
    ///   - label: The undo bar text.
    ///   - accountID: The account it belongs to; `nil` for app-wide actions (a sender rule).
    public init(kind: Kind, label: String, accountID: Int64? = nil) {
        self.id = UUID()
        self.kind = kind
        self.label = label
        self.accountID = accountID
    }

    /// Whether the offer is a send, or a deletion for good (either can be taken back only within its window).
    public var isSend: Bool {
        switch kind {
        case .send, .unsubscribeEmail, .inviteAnswer, .deletedForGood:
            return true
        case .move, .flag, .markedAllRead, .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled, .draftDiscarded, .themeRemoved, .ruleRemoved, .templateRemoved,
            .savedSearchRemoved, .snooze, .unsnooze, .scheduledSend, .done, .savedFiles, .copied, .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            return false
        }
    }

    /// The entry in the Outbox that undoing takes back; `nil` for anything but a message that was queued.
    var outboxID: Int64? {
        switch kind {
        case .send(let id), .unsubscribeEmail(let id, _), .inviteAnswer(let id, _, _), .scheduledSend(let id):
            return id
        case .move, .flag, .markedAllRead, .deletedForGood, .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled,
            .draftDiscarded, .themeRemoved, .ruleRemoved, .templateRemoved, .savedSearchRemoved, .snooze, .unsnooze, .done,
            .savedFiles, .copied, .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            return nil
        }
    }

    /// Whether it can be taken back only until a moment that comes by itself:
    /// mail leaves, or the server hears of a deletion. Such an Undo is asked of the core at once.
    var hasTimeLimit: Bool {
        switch kind {
        case .send, .unsubscribeEmail, .inviteAnswer, .deletedForGood, .scheduledSend:
            return true
        case .move, .flag, .markedAllRead, .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled,
            .draftDiscarded, .themeRemoved, .ruleRemoved, .templateRemoved, .savedSearchRemoved, .snooze, .unsnooze, .done,
            .savedFiles, .copied, .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            return false
        }
    }

    /// Whether taking it back opens the text it was written in: the next keys are typed there.
    var opensText: Bool {
        switch kind {
        case .send, .scheduledSend, .draftDiscarded:
            return true
        case .unsubscribeEmail, .inviteAnswer, .deletedForGood, .move, .flag, .markedAllRead, .remoteSender, .senderBlock,
            .senderAddress, .outgoingCancelled, .themeRemoved, .ruleRemoved, .templateRemoved, .savedSearchRemoved,
            .snooze, .unsnooze, .done, .savedFiles, .copied, .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            return false
        }
    }

    /// The message a move or flag changed; `nil` for a send.
    public var messageID: UInt64? {
        switch kind {
        case .move(_, let messageID), .flag(_, let messageID):
            return messageID
        case .markedAllRead, .deletedForGood, .send, .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled, .draftDiscarded, .themeRemoved, .ruleRemoved, .templateRemoved,
            .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze, .scheduledSend, .done, .savedFiles, .copied,
            .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            return nil
        }
    }
}

/// The undoable actions of this run, newest first: at most `capacity`, not
/// persisted. Any entry can be taken back later (the core applies the
/// opposite action), except a send or a deletion for good, which can only be
/// cancelled within its window; an expired one is dropped as soon as it would come next.
public struct UndoHistory: Equatable, Sendable {
    /// The most entries kept; older ones fall off.
    public static let capacity: Int = 20

    /// One recorded action.
    public struct Entry: Equatable, Sendable {
        /// The action.
        public let offer: UndoOffer
        /// When it was recorded.
        public let time: Date
        /// For a send: how long it can be cancelled, in seconds.
        public let sendWindow: TimeInterval
        /// When its command was given (`CommandTurn.given`); when it was recorded, for one without a turn.
        let given: ContinuousClock.Instant
    }

    /// The entries, newest first.
    public private(set) var entries: [Entry] = []
    /// How long a send can be cancelled, in seconds, unless its entry says otherwise.
    let sendWindow: TimeInterval

    /// Create an empty history.
    ///
    /// - Parameter sendWindow: How long a send can be cancelled by default, in seconds.
    public init(sendWindow: TimeInterval = 5) {
        self.sendWindow = sendWindow
    }

    /// Record an action, dropping the oldest beyond `capacity`. It goes
    /// under those whose command was given after its own.
    ///
    /// - Parameters:
    ///   - offer: The action.
    ///   - time: When it happened.
    ///   - sendWindow: For a send, how long it can be cancelled, in seconds
    ///     (the undo-send delay it was queued with); `nil` uses the default.
    ///   - given: When its command was given.
    mutating func push(
        _ offer: UndoOffer, at time: Date, sendWindow: TimeInterval? = nil, given: ContinuousClock.Instant = .now
    ) {
        let place: Int = entries.firstIndex { $0.given <= given } ?? entries.count
        entries.insert(
            Entry(offer: offer, time: time, sendWindow: sendWindow ?? self.sendWindow, given: given), at: place)
        if entries.count > Self.capacity {
            entries.removeLast(entries.count - Self.capacity)
        }
    }

    /// The action the next undo takes back: the newest one, skipping sends
    /// whose window has passed.
    ///
    /// - Parameter now: The current time.
    /// - Returns: The action, or `nil` when nothing can be undone.
    public func newest(now: Date) -> UndoOffer? {
        entries.first { !Self.isExpired($0, now: now) }?.offer
    }

    /// Drop every send whose window has passed.
    ///
    /// - Parameter now: The current time.
    public mutating func dropExpired(now: Date) {
        entries.removeAll { Self.isExpired($0, now: now) }
    }

    /// Remove one action (undone from the bar).
    ///
    /// - Parameter id: The offer's id.
    public mutating func remove(_ id: UUID) {
        entries.removeAll { $0.offer.id == id }
    }

    /// Put back an action whose undo failed, at the place its time gives it.
    ///
    /// - Parameter entry: The entry as it was; an expired one is dropped by the next undo.
    mutating func putBack(_ entry: Entry) {
        let place: Int = entries.firstIndex { $0.given <= entry.given } ?? entries.count
        entries.insert(entry, at: place)
        if entries.count > Self.capacity {
            entries.removeLast(entries.count - Self.capacity)
        }
    }

    /// Remove an account's actions (the account was removed).
    ///
    /// - Parameter accountID: The account.
    public mutating func removeAccount(_ accountID: Int64) {
        entries.removeAll { $0.offer.accountID == accountID }
    }

    /// Remove every action that matches (it can no longer be taken back).
    ///
    /// - Parameter isGone: Whether an action is to go.
    public mutating func remove(where isGone: (UndoOffer) -> Bool) {
        entries.removeAll { isGone($0.offer) }
    }

    /// Whether an entry is a send whose window has passed (at the window's end it is over).
    ///
    /// - Parameters:
    ///   - entry: The entry.
    ///   - now: The current time.
    /// - Returns: `true` for an expired send.
    private static func isExpired(_ entry: Entry, now: Date) -> Bool {
        entry.offer.isSend && now.timeIntervalSince(entry.time) >= entry.sendWindow
    }
}

/// Holds the undo offer on screen (it expires after five seconds) and the
/// undo history behind it (`z` / `⌘Z` take back its newest entry, without a
/// time limit).
@MainActor
@Observable
public final class UndoModel {
    /// The default offer lifetime, matching the core's undo window.
    public static let defaultWindow: Duration = .seconds(5)

    /// The offer on screen, if any.
    public private(set) var offer: UndoOffer?
    /// The undoable actions of this run, newest first.
    public private(set) var history: UndoHistory

    /// Called whenever an offer is shown (another toast then gives way).
    @ObservationIgnored var onPresent: (@MainActor () -> Void)?
    /// Actions being undone, by offer, as they were in the history.
    @ObservationIgnored private var taken: [UUID: UndoHistory.Entry] = [:]
    /// How long an offer stays.
    @ObservationIgnored private let window: Duration
    /// Waits for the window; injected so tests need not wait.
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// The running expiry timer; exposed to tests so they can await it.
    @ObservationIgnored public private(set) var expiryTask: Task<Void, Never>?
    /// The clock that decides whether a send can still be cancelled.
    @ObservationIgnored private let now: @MainActor () -> Date

    /// Create a model.
    ///
    /// - Parameters:
    ///   - window: How long an offer stays.
    ///   - sleep: How to wait; defaults to `Task.sleep(for:)` (see ``RealSleep``).
    ///   - now: The clock for the send window (tests move it).
    public init(
        window: Duration = UndoModel.defaultWindow,
        sleep: @escaping @Sendable (Duration) async throws -> Void = RealSleep.wait,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.window = window
        self.sleep = sleep
        self.now = now
        self.history = UndoHistory(sendWindow: Self.seconds(UndoModel.defaultWindow))
    }

    /// A duration in seconds.
    ///
    /// - Parameter duration: The duration.
    /// - Returns: Seconds.
    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts: (seconds: Int64, attoseconds: Int64) = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    /// The action the next `z` / `⌘Z` takes back, if any.
    public var newest: UndoOffer? {
        history.newest(now: now())
    }

    /// Show a new offer, replacing any earlier one, and start its timer. One
    /// whose command was given before that of the offer shown, and only took
    /// longer, is recorded alone, unless its time is limited.
    ///
    /// - Parameters:
    ///   - offer: The offer.
    ///   - lifetime: How long this offer stays and, for a send, how long it
    ///     can be cancelled (its undo-send delay); `nil` uses the model's window.
    public func present(_ offer: UndoOffer, lifetime: Duration? = nil) {
        history.push(
            offer, at: now(), sendWindow: lifetime.map(Self.seconds), given: CommandTurn.Scope.current?.given ?? .now)
        guard offer.hasTimeLimit || history.entries.first?.offer == offer || self.offer == nil else {
            // The bar is about something done after it.
            return
        }
        expiryTask?.cancel()
        self.offer = offer
        Announcer.say(offer.label)
        onPresent?()
        let window: Duration = lifetime ?? self.window
        let sleep: @Sendable (Duration) async throws -> Void = self.sleep
        expiryTask = Task { @MainActor [weak self] in
            do {
                try await sleep(window)
            } catch {
                return
            }
            guard let self, self.offer == offer else {
                return
            }
            self.offer = nil
        }
    }

    /// Show a bar that only says something was done (`Kind.done`, `Kind.savedFiles`, `Kind.copied`): it
    /// replaces any earlier bar, goes after the usual time, and is not
    /// added to the history, so `z` / `⌘Z` never reach it.
    ///
    /// - Parameter offer: The bar's offer.
    public func announce(_ offer: UndoOffer) {
        expiryTask?.cancel()
        self.offer = offer
        Announcer.say(offer.label)
        onPresent?()
        let window: Duration = self.window
        let sleep: @Sendable (Duration) async throws -> Void = self.sleep
        expiryTask = Task { @MainActor [weak self] in
            do {
                try await sleep(window)
            } catch {
                return
            }
            guard let self, self.offer == offer else {
                return
            }
            self.offer = nil
        }
    }

    /// The entries that can still be taken back, oldest first; expired sends are dropped.
    ///
    /// - Returns: The entries.
    func usableEntries() -> [UndoHistory.Entry] {
        history.dropExpired(now: now())
        return history.entries.reversed()
    }

    /// Remove one action from the history, and from the bar when that shows
    /// it: the caller undoes it.
    ///
    /// - Parameter chosen: The action.
    func take(_ chosen: UndoOffer) {
        taken[chosen.id] = history.entries.first { $0.offer.id == chosen.id }
        history.remove(chosen.id)
        if offer?.id == chosen.id {
            dismiss()
        }
    }

    /// End the undo of an action handed out by `take`.
    ///
    /// - Parameters:
    ///   - offer: The action.
    ///   - failed: Whether an error kept it from being undone, with nothing
    ///     changed: it goes back into the history, so the next `z` / `⌘Z`
    ///     tries again. Not for one that can no longer be undone.
    func undoEnded(_ offer: UndoOffer, failed: Bool) {
        guard let entry = taken.removeValue(forKey: offer.id), failed else {
            return
        }
        history.putBack(entry)
    }

    /// The undo offer of a send: the "Undo" link of the send's row in its
    /// conversation takes that. None for a send whose window has passed.
    ///
    /// - Parameter outboxID: The queued message.
    /// - Returns: The offer, or `nil` when none of that send is left.
    func sendOffer(outboxID: Int64) -> UndoOffer? {
        usableEntries().map(\.offer).first { offer in
            if case .send(outboxID) = offer.kind { true } else { false }
        }
    }

    /// Drop an account's actions (the account was removed), and the bar when it showed one.
    ///
    /// - Parameter accountID: The account.
    public func forget(accountID: Int64) {
        taken = taken.filter { $0.value.offer.accountID != accountID }
        history.removeAccount(accountID)
        if offer?.accountID == accountID {
            dismiss()
        }
    }

    /// Drop the actions that can no longer be taken back (what they acted
    /// on went away), and the bar when it showed one.
    ///
    /// - Parameter isGone: Whether an action is to go.
    public func forget(where isGone: (UndoOffer) -> Bool) {
        taken = taken.filter { !isGone($0.value.offer) }
        history.remove(where: isGone)
        if let offer, isGone(offer) {
            dismiss()
        }
    }

    /// The keys of the files of removed templates that undo can still
    /// bring back (the bar's offer and the history).
    public var removedTemplateFileKeys: [String] {
        let keys: [String] = (history.entries.map(\.offer) + [offer].compactMap { $0 }).flatMap { offer -> [String] in
            switch offer.kind {
            case .templateRemoved(let template):
                return template.files.map(\.key)
            case .move, .flag, .markedAllRead, .deletedForGood, .send, .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled, .draftDiscarded,
                .themeRemoved, .ruleRemoved, .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze,
                .scheduledSend, .done, .savedFiles, .copied, .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
                return []
            }
        }
        return Array(Set(keys)).sorted()
    }

    /// Remove the current offer without undoing it.
    public func dismiss() {
        expiryTask?.cancel()
        expiryTask = nil
        offer = nil
    }
}
