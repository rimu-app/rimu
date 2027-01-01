import Foundation
import Observation
import RimuCore

/// The rendering state of one message body.
public enum BodyState: Equatable, Sendable {
    /// Not rendered (collapsed and never opened).
    case notLoaded
    /// Being rendered.
    case loading
    /// Rendered.
    case loaded(RenderedBody)
    /// Rendering failed, with a short reason.
    case failed(String)
}

/// One message of the open conversation.
public struct ThreadMessage: Equatable, Identifiable, Sendable {
    /// The message.
    public var message: MessageRow
    /// Whether it is expanded (body shown) or a one-line row.
    public var isExpanded: Bool
    /// Its body.
    public var body: BodyState
    /// Its header details, once loaded.
    public var details: MessageDetailsInfo?
    /// What can be translated of it, once its body was rendered; `nil` when
    /// nothing can (its language is unknown, is the language mail is
    /// translated into, or has no models).
    public var translatable: TranslatableMessage?
    /// Whether it is shown translated.
    public var translation: TranslationPhase = .original
    /// The language it is shown translated into, as the core's code; `nil`
    /// while it is shown as it was written.
    public var translatedInto: String?

    /// The message id.
    public var id: UInt64 { message.id }
}

/// A message that can be translated: its language and what that needs.
public struct TranslatableMessage: Equatable, Sendable {
    /// The language it is written in, as the core's code.
    public let language: String
    /// Bytes of models to download before it can be translated; 0 when
    /// they are on this Mac.
    public let downloadBytes: UInt64
}

/// Whether a message is shown translated.
public enum TranslationPhase: Equatable, Sendable {
    /// As it was written.
    case original
    /// Being translated; the original is shown meanwhile.
    case translating
    /// Translated, with its translated subject.
    case translated(subject: String)
}

/// An end of a thread, for the jumps `Shift+P` and `Shift+N`.
public enum ThreadEnd: Equatable, Sendable {
    /// The oldest message.
    case first
    /// The newest message.
    case last
}

/// What the reading pane shows.
public enum ReaderState: Equatable, Sendable {
    /// No message selected.
    case empty
    /// The conversation is being loaded; the list row is shown meanwhile.
    case loading(MessageRow)
    /// The conversation (or a single message), oldest first, for a list row.
    case thread(MessageRow, [ThreadMessage])
    /// Loading failed, with a short reason.
    case failed(MessageRow, String)

    /// The list row shown, if any.
    public var row: MessageRow? {
        switch self {
        case .empty:
            return nil
        case .loading(let row), .thread(let row, _), .failed(let row, _):
            return row
        }
    }

    /// The messages, oldest first; empty unless a thread is shown.
    public var messages: [ThreadMessage] {
        switch self {
        case .thread(_, let messages):
            return messages
        case .empty, .loading, .failed:
            return []
        }
    }
}

/// A message that waits to be expanded.
private struct WaitingMessage {
    /// The message.
    let id: UInt64
    /// Whether it expands only while it is unread.
    let ifUnread: Bool
    /// Whether somebody looks at the conversation now; `nil` for a message
    /// the conversation was opened with, which expands in any case.
    let isSeen: (@MainActor () -> Bool)?
}

/// The open conversation: which messages are expanded, their rendered bodies
/// and details, and which may load remote content.
///
/// Opening shows earlier messages collapsed and expands one: the first unread
/// message if any is unread, else the newest. Expanding renders lazily. Each
/// call that expands messages returns them, so the caller can mark exactly
/// those read.
@MainActor
@Observable
public final class ReaderModel {
    /// What the pane shows.
    public private(set) var state: ReaderState = .empty {
        didSet {
            if oldValue.row?.threadId != state.row?.threadId {
                find.reset()
            }
            tellNewest()
            updateMessageMenu()
            if !isLoading {
                let waiting: [CheckedContinuation<Void, Never>] = waitingForLoad
                waitingForLoad = []
                waiting.forEach { $0.resume() }
            }
        }
    }
    /// The message window it is in for good (`MailTab.id`), also once that is
    /// closed; `nil` for the main window's reading pane and mail tabs.
    @ObservationIgnored var messageWindow: UUID?
    /// When a message was last expanded here, or a conversation opened.
    @ObservationIgnored private(set) var expandedAt: ContinuousClock.Instant = .now
    /// Those who wait until nothing is being loaded (`finishedLoading`).
    @ObservationIgnored private var waitingForLoad: [CheckedContinuation<Void, Never>] = []
    /// The thread's focused message: where `n`/`p` move from (and, once they
    /// were used, where replies go). Opening focuses the first message the
    /// opening rules expand.
    public private(set) var focusedID: UInt64?
    /// Whether `n`/`p` moved the focus in this thread: the focused message
    /// then shows its accent bar and replies go to it.
    public private(set) var showsFocus: Bool = false
    /// Bumped each time `n`/`p` moves the focus, so the view scrolls the
    /// focused message's header into view.
    public private(set) var focusMoves: Int = 0
    /// The focused message when `n`/`p` expanded it on arrival: leaving it
    /// with `n`/`p` collapses it again.
    @ObservationIgnored private var expandedOnArrival: UInt64?
    /// The message the conversation was opened on (`show`'s `target`), if one was named.
    private var askedID: UInt64?
    /// The mailbox the conversation was opened from, which decides whether
    /// it shows mail in Trash or Junk. It stays until the conversation is
    /// opened again, also when the row's message moves and the row, which
    /// actions go through, names another one. When it was not known then,
    /// it is the first one that a refresh finds.
    private(set) var openedFrom: Int64?
    /// Counts what the reader was asked to show (`show`, `clear`): a load
    /// that another one overtook changes nothing any more, also when both
    /// are of the same list row.
    @ObservationIgnored private(set) var loads: Int = 0
    /// Counts what somebody chose to read here: an opening, or a message
    /// expanded, collapsed or moved to. One that waits for a read leaves
    /// alone what was chosen after it.
    ///
    /// The main window's count (`UserChoices`) does not do for that: what is
    /// chosen elsewhere in the window takes nothing from a conversation that
    /// was opened here, and a message window's reader has nothing to do with it.
    @ObservationIgnored private(set) var choices: Int = 0
    /// The mailbox of the row the conversation was opened with last, or the
    /// first one a refresh found when that was not known.
    @ObservationIgnored private var loadingMailbox: Int64?
    /// The message that decides whether the conversation still counts as
    /// opened from `openedFrom` (`ReaderOpening.asBeforeIfShown`), until a
    /// read of it succeeded; `nil` when that is decided.
    @ObservationIgnored private var undecidedHit: UInt64?
    /// The messages still to be expanded, in order: those the conversation
    /// opens with and unread ones that arrived. Every load and refresh
    /// under way takes from this one list, so a message read or gone
    /// meanwhile is not expanded by an earlier one.
    @ObservationIgnored private var toExpand: [WaitingMessage] = []
    /// The refresh asked for while the conversation loads: it is made once
    /// the conversation is shown. Its row can belong to the conversation
    /// this one became part of.
    @ObservationIgnored private var refreshAfterLoad: (row: MessageRow, isSeen: @MainActor () -> Bool)?
    /// Counts the refreshes asked for (`reloadThread`).
    @ObservationIgnored private var refreshes: Int = 0
    /// The latest refresh whose answer is shown: one asked for earlier
    /// that ends later has nothing newer to say.
    @ObservationIgnored private var shownRefresh: Int = 0
    /// Whether the conversation's messages are not known: it could not be
    /// read and only its list row is shown, or it was read and has none any
    /// more (it became part of another one, or was deleted) and those shown
    /// are from before.
    private var isPartial: Bool = false {
        didSet {
            updateMessageMenu()
        }
    }
    /// Whether the conversation could not be read when it was opened, and
    /// was not since: only its row is shown, so other messages that a
    /// refresh finds did not arrive.
    @ObservationIgnored private var showsRowOnly: Bool = false
    /// Earlier messages folded into the "Older messages" row, oldest first;
    /// empty once unfolded (until the conversation opens again).
    public private(set) var foldedIDs: [UInt64] = []
    /// Messages the user loaded remote content for once ("Load once"), this session only.
    public private(set) var remoteAllowed: Set<UInt64> = []
    /// The places of the open quotes in the bodies on screen where one was
    /// opened or closed, by message; the others are as their documents have them.
    @ObservationIgnored var openQuotes: [UInt64: [Int]] = [:]
    /// Messages shown translated ("Translate"), this session only.
    public private(set) var translatedIDs: Set<UInt64> = []
    /// Messages the user wants as they were written ("Show original"), or
    /// whose translation failed: "always translate" leaves them alone.
    public private(set) var originalIDs: Set<UInt64> = []
    /// The words of the search the conversation was opened from: marked in
    /// its bodies and picked out in its subject, senders, previews and
    /// attachment names. `nil` when it was not opened from a search, was
    /// found by meaning alone, or the search has ended.
    public private(set) var highlight: SearchHighlight?
    /// Whether the shown row stands for a conversation.
    @ObservationIgnored private var showsConversation: Bool = false
    /// The quick reply under the shown conversation, once one was opened
    /// (or a saved one restored); dropped when another conversation opens.
    public var quickReply: QuickReplyModel? {
        didSet {
            if let oldValue, oldValue !== quickReply {
                oldValue.leftReader()
            }
            tellNewest()
        }
    }
    /// Counts the times a quick reply was asked for here, and the changes
    /// of conversation: only the latest request opens a box, and only
    /// while the conversation it was made in is still shown.
    @ObservationIgnored var quickReplyRequests: Int = 0
    /// The message whose trackers popover is open (the note's trackers
    /// link), if any; one at a time (see `ReaderModel+Trackers`).
    public internal(set) var trackersPopover: UInt64?
    /// The message whose (i) popover is open (the note's "Why" button), if
    /// any; one at a time, never with a trackers popover (see `ReaderModel+Why`).
    public internal(set) var whyPopover: UInt64?
    /// The message whose signature popover is open (the mark after the
    /// sender's address on signed mail), if any; one at a time, never with
    /// another popover (see `ReaderModel+Signing`).
    public internal(set) var signingPopover: UInt64?
    /// The message whose encryption popover is open (the lock after the
    /// sender's address on encrypted mail that was opened), if any; one at
    /// a time, never with another popover (see `ReaderModel+Encryption`).
    public internal(set) var encryptionPopover: UInt64?
    /// The message whose remote content popover is open (the sender row's
    /// shield button, for an always-loaded sender), if any; one at a time,
    /// never with another popover (see `ReaderModel+RemoteContentPopover`).
    public internal(set) var remoteContentPopover: UInt64?
    /// The message whose "Unsubscribe" confirmation popover is open (the
    /// sender row's link), if any; one at a time, never with another
    /// popover (see `ReaderModel+Unsubscribe`).
    public internal(set) var unsubscribePopover: UInt64? {
        didSet {
            // A failure belongs to the popover it happened in.
            if unsubscribePopover != oldValue {
                unsubscribeFailed = false
            }
        }
    }
    /// Whether the open "Unsubscribe" popover's one-click request failed:
    /// the popover then says so and offers "Try Again". Cleared whenever
    /// the popover closes or another opens.
    public internal(set) var unsubscribeFailed: Bool = false
    /// The message whose translation menu is open (the chevron of the
    /// translation part of its note), if any; one at a time, never with
    /// another popover (see `ReaderModel+TranslationMenu`).
    public internal(set) var translationMenu: UInt64?
    /// The message whose invitation card has its "Change" menu open, if
    /// any; one at a time, never with another popover (see `ReaderModel+InviteMenu`).
    public internal(set) var inviteMenu: UInt64?
    /// The open "More" menu of a message's sender row, if any; one at a
    /// time, never with another popover (see `ReaderModel+MessageMenu`).
    public internal(set) var messageMenu: MessageMenuState?
    /// The link under the pointer or keyboard focus in this reader's message
    /// bodies, for the link destination label.
    public let linkHover: LinkHoverModel = LinkHoverModel()
    /// Find in message: the bar over this reader's pane. Another
    /// conversation closes it.
    let find: FindInMessageModel = FindInMessageModel()
    /// The shown conversation's replies and forwards still waiting to go out
    /// (queued or failed), oldest first: its "Outgoing message" rows, the
    /// last rows of the thread card. Empty unless a conversation is shown.
    public private(set) var outgoing: [OutboxEntry] = []
    /// Development snapshots only: the sample outgoing rows stay (reloads keep them).
    @ObservationIgnored private var pinnedOutgoing: Bool = false

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// How many levels of quoted messages a mail shows when it is opened.
    @ObservationIgnored let shownQuotes: @MainActor () -> ShownQuotes
    /// The language mail is translated into; `nil` when this build cannot translate.
    @ObservationIgnored private let translationTarget: @MainActor () -> String?
    /// The languages whose mail opens translated (the Translation preference).
    @ObservationIgnored private let alwaysTranslated: @MainActor () -> [String]
    /// Whether a message is shown simplified (`SimplifiedChoices`).
    @ObservationIgnored let simplifies: @MainActor (UInt64) -> Bool

    /// Create a model.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - shownQuotes: How many levels of quoted messages a mail shows
    ///     when it is opened (the General preference); read at each render.
    ///   - alwaysTranslated: The languages whose mail opens translated.
    ///   - translationTarget: The language mail is translated into (the
    ///     Translation preference), `nil` when this build cannot translate;
    ///     read at each render.
    ///   - simplifies: Whether a message is shown simplified (its own
    ///     choice, else the Reading preference); read at each render.
    public init(
        service: MailService, shownQuotes: @escaping @MainActor () -> ShownQuotes = { .none },
        translationTarget: @escaping @MainActor () -> String? = { nil },
        alwaysTranslated: @escaping @MainActor () -> [String] = { [] },
        simplifies: @escaping @MainActor (UInt64) -> Bool = { _ in false }
    ) {
        self.service = service
        self.simplifies = simplifies
        self.shownQuotes = shownQuotes
        self.translationTarget = translationTarget
        self.alwaysTranslated = alwaysTranslated
        find.order = { [weak self] in self?.visibleMessages.filter(\.isExpanded).map(\.id) ?? [] }
    }

    /// Loads inline images for the web view's `rimu-cid:` handler, off the main thread.
    public var inlineImageLoader: CIDSchemeHandler.Loader {
        let service: MailService = self.service
        return { messageID, contentID in
            // A message view always has a message; without one there is nothing to serve.
            guard let messageID else {
                return nil
            }
            return try await Background.run { try service.inlineImage(messageId: messageID, contentId: contentID) }
        }
    }

    /// The messages on screen, oldest first: all but the folded ones.
    public var visibleMessages: [ThreadMessage] {
        guard !foldedIDs.isEmpty else {
            return state.messages
        }
        let folded: Set<UInt64> = Set(foldedIDs)
        return state.messages.filter { !folded.contains($0.id) }
    }

    /// The folded messages, oldest first (for the "Older messages" row).
    public var foldedMessages: [MessageRow] {
        let folded: Set<UInt64> = Set(foldedIDs)
        return state.messages.filter { folded.contains($0.id) }.map(\.message)
    }

    /// Show the folded messages as collapsed rows, in place (a click on the
    /// "Older messages" row). They fold again the next time the conversation opens.
    public func unfold() {
        foldedIDs = []
    }

    /// Messages the thread header counts: the conversation's messages plus
    /// its outgoing rows ("N messages").
    public var messageCount: Int {
        state.messages.count + outgoing.count
    }

    /// Header details of the focused message, once loaded.
    public var details: MessageDetailsInfo? {
        state.messages.first { $0.id == focusedID }?.details
    }

    /// The message the conversation was opened on when it is not among
    /// those shown: the conversation could not be read, or no longer has it.
    var missingID: UInt64? {
        guard let askedID, !state.messages.isEmpty, !state.messages.contains(where: { $0.id == askedID }) else {
            return nil
        }
        return askedID
    }

    /// The message the conversation was opened on when that was read and
    /// does not have it; `nil` also when it could not be read.
    var absentID: UInt64? {
        isPartial ? nil : missingID
    }

    /// The conversation's newest message, once the conversation is read.
    public var newestMessageID: UInt64? {
        isPartial ? nil : state.messages.last?.id
    }

    /// Whether the conversation is known not to have a message.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: `false` also while it loads or could not be read.
    func lacks(_ messageID: UInt64) -> Bool {
        newestMessageID != nil && !state.messages.contains { $0.id == messageID }
    }

    /// Tell the quick reply the conversation's messages and the newest one
    /// as the reader knows them now, or that they are not known.
    private func tellNewest() {
        guard let quickReply, quickReply.threadID == state.row?.threadId else {
            return
        }
        let newest: UInt64? = newestMessageID
        quickReply.conversationIDs = newest == nil ? nil : Set(state.messages.map(\.id))
        if quickReply.newestID != newest {
            quickReply.newestID = newest
        }
    }

    /// The message replies go to: the focused one once `n`/`p` were used,
    /// else the newest expanded message; while the conversation loads, and
    /// with every message collapsed, the one it was opened on (a child
    /// row, a search hit), else the list row's own, or the newest shown once
    /// that one left the conversation. When the one it was
    /// opened on is not shown (`missingID`), another one that is does not
    /// take its place.
    public var replyTargetID: UInt64? {
        if showsFocus, let focusedID {
            return focusedID
        }
        if let missingID {
            return missingID
        }
        if let chosen = state.messages.last(where: { $0.isExpanded })?.id ?? askedID {
            return chosen
        }
        let rowID: UInt64? = state.row?.id
        return state.messages.contains { $0.id == rowID } ? rowID : state.messages.last?.id ?? rowID
    }

    /// Whether the conversation is being loaded.
    var isLoading: Bool {
        if case .loading = state {
            return true
        }
        return false
    }

    /// How the messages of the open conversation are read now.
    ///
    /// - Parameter row: A row of it.
    /// - Returns: The query, which decides the mailbox the conversation
    ///   counts as opened from when that is not decided yet.
    func query(for row: MessageRow) -> ConversationQuery {
        ConversationQuery(
            threadID: row.threadId, openedMessage: row.id, openedFrom: openedFrom ?? row.mailboxId, undecidedHit: undecidedHit,
            otherwiseFrom: loadingMailbox)
    }

    /// Whether another read decided from where the conversation counts as
    /// opened after a query was made that was to decide it: its answer can
    /// be of the other mailbox, and the messages are read again.
    ///
    /// - Parameter query: The query.
    /// - Returns: `false` for a query made when that was decided.
    private func isDecided(since query: ConversationQuery) -> Bool {
        query.undecidedHit != nil && undecidedHit == nil
    }

    /// Take over from where the conversation counts as opened, once its
    /// messages were read. The first read that succeeds decides it, also
    /// one made for a reply; the caller checks that the reader still asks
    /// the same.
    ///
    /// - Parameter answer: What was read.
    func decideMailbox(_ answer: ConversationQuery.Answer) {
        guard undecidedHit != nil else {
            return
        }
        undecidedHit = nil
        if answer.isOtherwise {
            openedFrom = loadingMailbox
        }
    }

    /// Wait until no conversation is being loaded here.
    func finishedLoading() async {
        while isLoading {
            await withCheckedContinuation { waitingForLoad.append($0) }
        }
    }

    /// Whether a message is expanded and the one a new reply answers.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: `false` also while the conversation loads.
    func answers(_ messageID: UInt64) -> Bool {
        replyTargetID == messageID && state.messages.contains { $0.id == messageID && $0.isExpanded }
    }

    /// Open a list row: load its conversation (when `conversation` and it has
    /// more than one message, or a message to expand is given), then fold,
    /// collapse and expand its messages by `ThreadFolding`: the given message,
    /// else every unread one, else the newest expands; long runs of earlier
    /// read messages fold. Focus goes to the first expanded message.
    ///
    /// - Parameters:
    ///   - row: The list row.
    ///   - conversation: Whether to show the row's conversation.
    ///   - target: A message of the conversation to expand (a search hit
    ///     opened with its conversation); `nil` for the default choice.
    ///   - highlight: The words of the search the row was opened from, to
    ///     show highlighted; `nil` for none.
    ///   - opening: Which mailbox it counts as opened from (`openedFrom`).
    ///   - isChoice: Whether it counts in `choices`; `false` for what was
    ///     asked for before something else was.
    /// - Returns: The messages expanded (to be marked read).
    @discardableResult
    public func show(
        _ row: MessageRow, conversation: Bool, expanding target: UInt64? = nil, highlight: SearchHighlight? = nil,
        opening: ReaderOpening = .ofRow, isChoice: Bool = true
    ) async -> [MessageRow] {
        await finishShow(
            beginShow(
                row, conversation: conversation, expanding: target, highlight: highlight, opening: opening,
                isChoice: isChoice))
    }

    /// The part of `show` that waits for nothing: the reader is about the
    /// row from here on, and shows that its conversation loads.
    ///
    /// - Parameters:
    ///   - row: The list row.
    ///   - conversation: Whether to show the row's conversation.
    ///   - target: A message of the conversation to expand; `nil` for the default choice.
    ///   - highlight: The words to show highlighted; `nil` for none.
    ///   - opening: Which mailbox it counts as opened from.
    ///   - isChoice: Whether it counts in `choices`.
    /// - Returns: The load, for `finishShow`.
    func beginShow(
        _ row: MessageRow, conversation: Bool, expanding target: UInt64? = nil, highlight: SearchHighlight? = nil,
        opening: ReaderOpening = .ofRow, isChoice: Bool = true
    ) -> ReaderLoad {
        expandedAt = .now
        loadingMailbox = row.mailboxId
        switch opening {
        case .ofRow:
            openedFrom = row.mailboxId
            undecidedHit = nil
            choices += isChoice ? 1 : 0
        case .asBefore:
            undecidedHit = nil
        case .asBeforeIfShown:
            undecidedHit = target ?? row.id
            choices += isChoice ? 1 : 0
        }
        if quickReply?.threadID != row.threadId {
            dropQuickReply()
        }
        if state.row?.threadId != row.threadId {
            quickReplyRequests += 1
        }
        loads += 1
        toExpand = []
        refreshAfterLoad = nil
        isPartial = false
        showsRowOnly = false
        self.highlight = highlight
        state = .loading(row)
        trackersPopover = nil
        whyPopover = nil
        remoteContentPopover = nil
        signingPopover = nil
        encryptionPopover = nil
        unsubscribePopover = nil
        translationMenu = nil
        inviteMenu = nil
        messageMenu = nil
        linkHover.clear()
        focusedID = nil
        showsFocus = false
        expandedOnArrival = nil
        askedID = target
        showsConversation = conversation
        if !pinnedOutgoing {
            outgoing = []
        }
        return ReaderLoad(number: loads, row: row, conversation: conversation, target: target)
    }

    /// Read the conversation of a row that began to show, and expand its messages.
    ///
    /// - Parameter opening: What `beginShow` returned.
    /// - Returns: The messages expanded (to be marked read); none, and
    ///   nothing is read, when something else is shown by now.
    func finishShow(_ opening: ReaderLoad) async -> [MessageRow] {
        let load: Int = opening.number
        guard load == loads else {
            return []
        }
        let row: MessageRow = opening.row
        let target: UInt64? = opening.target
        var messages: [MessageRow] = [row]
        var waiting: [OutboxEntry] = []
        if opening.conversation {
            let service: MailService = self.service
            let threadID: Int64 = row.threadId
            let loadsThread: Bool = row.threadCount > 1 || target != nil
            var answer: ConversationQuery.Answer?
            var query: ConversationQuery
            var reads: Int = 0
            repeat {
                reads += 1
                let asked: ConversationQuery = self.query(for: row)
                query = asked
                (answer, waiting) = await Background.value {
                    (loadsThread ? try? asked.read(service) : nil, (try? service.threadOutgoing(threadId: threadID)) ?? [])
                }
                guard load == loads else {
                    return []
                }
            } while isDecided(since: query)
            if let answer {
                decideMailbox(answer)
            }
            if let loaded = answer?.messages, !loaded.isEmpty {
                messages = loaded
                if reads > 1, !loaded.contains(where: { $0.id == target }) {
                    // It was there when that was decided and left since: replies go to what is shown.
                    askedID = nil
                }
            }
            isPartial = loadsThread && answer?.messages.isEmpty != false
            showsRowOnly = isPartial
        }
        if !pinnedOutgoing {
            outgoing = waiting
        }
        let plan: ThreadFoldPlan = ThreadFolding.plan(
            messages.map { ThreadFolding.Item(id: $0.id, isRead: $0.isRead) }, opened: target)
        foldedIDs = plan.folded
        state = .thread(row, messages.map { ThreadMessage(message: $0, isExpanded: false, body: .notLoaded) })
        // Set before the bodies are read: `n`/`p` used meanwhile move it on.
        focusedID = plan.expanded.first
        let unread: Set<UInt64> = Set(messages.filter { !$0.isRead }.map(\.id))
        toExpand = plan.expanded.map { WaitingMessage(id: $0, ifUnread: unread.contains($0), isSeen: nil) }
        // A change stored while this was read may not be in it.
        let refreshing: Task<[MessageRow], Never>? = refreshAfterLoad.map { wanted in
            Task {
                // Opened again before this ran, the row is that of the earlier opening.
                guard load == self.loads else {
                    return []
                }
                return await self.reloadThread(row: wanted.row, movedFrom: row.threadId, isSeen: wanted.isSeen)
            }
        }
        refreshAfterLoad = nil
        let expanded: [MessageRow] = await expandWaiting(load)
        return expanded + (await refreshing?.value ?? [])
    }

    /// Expand the messages that wait for it (`toExpand`), one after the
    /// other, until something else is shown. One that was unread when it
    /// was listed and is read by now stays collapsed, and so does one that
    /// arrived while nobody looks at the conversation, also when they
    /// stopped looking while its body was read.
    ///
    /// - Parameter load: The load they belong to (`loads`).
    /// - Returns: The messages newly expanded and still shown (to be marked read).
    private func expandWaiting(_ load: Int) async -> [MessageRow] {
        var expanded: [MessageRow] = []
        while load == loads, !toExpand.isEmpty {
            let next: WaitingMessage = toExpand.removeFirst()
            guard let message = state.messages.first(where: { $0.id == next.id })?.message,
                !(next.ifUnread && message.isRead), next.isSeen?() != false
            else {
                continue
            }
            // The focus stays where it is.
            let opened: [MessageRow] = await open(next.id, focusing: false)
            if load == loads, !opened.isEmpty, next.isSeen?() == false {
                update(next.id) { $0.isExpanded = false }
                continue
            }
            // One that another choice took off the screen was not read.
            expanded += load == loads ? opened : []
        }
        return expanded
    }

    /// Expand a message (a click on its row) and focus it. It then counts as
    /// expanded by the user: `n`/`p` leaving it keep it expanded.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - isChoice: Whether it counts in `choices`; `false` for what was
    ///     asked for before something else was.
    /// - Returns: The message if it was newly expanded, else nothing.
    @discardableResult
    public func expand(_ id: UInt64, isChoice: Bool = true) async -> [MessageRow] {
        guard let arrival = beginExpand(id, isChoice: isChoice) else {
            return []
        }
        return await finishFocus(arrival)
    }

    /// The part of `expand` that waits for nothing: the message has the focus.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - isChoice: Whether it counts in `choices`.
    /// - Returns: The message, for `finishFocus`; `nil` when it is not shown.
    func beginExpand(_ id: UInt64, isChoice: Bool = true) -> FocusMove? {
        choices += isChoice ? 1 : 0
        expandedOnArrival = nil
        if missingID != nil {
            // The user turned to a message that is shown.
            askedID = nil
        }
        return beginOpen(id, focusing: true)
    }

    /// Expand a message, rendering it if needed.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - focusing: Whether the focus moves to it.
    /// - Returns: The message if it was newly expanded, else nothing.
    private func open(_ id: UInt64, focusing: Bool) async -> [MessageRow] {
        guard let arrival = beginOpen(id, focusing: focusing) else {
            return []
        }
        return await finishFocus(arrival)
    }

    /// The part of `open` that waits for nothing: the message is expanded, its text may still be missing.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - focusing: Whether the focus moves to it.
    /// - Returns: The message, for `finishFocus`; `nil` when it is not shown.
    private func beginOpen(_ id: UInt64, focusing: Bool) -> FocusMove? {
        guard let message = state.messages.first(where: { $0.id == id }) else {
            return nil
        }
        if focusing {
            focusedID = id
        }
        if focusing {
            expandedAt = .now
        }
        update(id) { $0.isExpanded = true }
        return FocusMove(id: id, wasExpanded: message.isExpanded)
    }

    /// Render the message the focus came to, if needed.
    ///
    /// - Parameter arrival: The message.
    /// - Returns: The message if it was newly expanded (to be marked read), else nothing.
    func finishFocus(_ arrival: FocusMove) async -> [MessageRow] {
        guard let message = state.messages.first(where: { $0.id == arrival.id }) else {
            return []
        }
        if case .notLoaded = message.body {
            await render(arrival.id, withDetails: true)
        }
        return arrival.wasExpanded ? [] : state.messages.filter { $0.id == arrival.id }.map(\.message)
    }

    /// Expand a collapsed message, or collapse an expanded one (a click on its header).
    ///
    /// - Parameter id: The message.
    /// - Returns: The message if it was newly expanded.
    @discardableResult
    public func toggle(_ id: UInt64) async -> [MessageRow] {
        guard let arrival = beginToggle(id) else {
            return []
        }
        return await finishFocus(arrival)
    }

    /// The part of `toggle` that waits for nothing.
    ///
    /// - Parameter id: The message.
    /// - Returns: The message when it expands, for `finishFocus`; else `nil`.
    func beginToggle(_ id: UInt64) -> FocusMove? {
        guard let message = state.messages.first(where: { $0.id == id }) else {
            return nil
        }
        if message.isExpanded {
            choices += 1
            if expandedOnArrival == id {
                expandedOnArrival = nil
            }
            update(id) { $0.isExpanded = false }
            if focusedID == id {
                focusedID = state.messages.last { $0.isExpanded }?.id
            }
            return nil
        }
        return beginExpand(id)
    }

    /// Move the focus to the next or previous message of the thread (`n`/`p`);
    /// at the ends nothing happens. Leaving puts the message back as it was
    /// before `n`/`p` arrived: one they expanded collapses again. Arriving
    /// expands a collapsed message (and remembers that); a folded one first
    /// opens the "Older messages" row. After the first move the focused
    /// message shows its bar and replies go to it.
    ///
    /// - Parameter delta: Steps; positive moves to newer messages.
    /// - Returns: The message if it was newly expanded (to be marked read).
    @discardableResult
    public func focus(by delta: Int) async -> [MessageRow] {
        guard let arrival = moveFocus(by: delta) else {
            return []
        }
        return await finishFocus(arrival)
    }

    /// The part of `focus(by:)` that waits for nothing.
    ///
    /// - Parameter delta: Steps; positive moves to newer messages.
    /// - Returns: Where the focus came to, for `finishFocus`; `nil` when it stayed.
    func moveFocus(by delta: Int) -> FocusMove? {
        let messages: [ThreadMessage] = state.messages
        guard !messages.isEmpty else {
            return nil
        }
        let current: Int = messages.firstIndex { $0.id == focusedID } ?? (messages.count - 1)
        return moveFocus(index: min(max(current + delta, 0), messages.count - 1))
    }

    /// Jump the focus to the first or last message of the thread
    /// (`Shift+P`/`Shift+N`); when it is already there nothing happens.
    /// Leaving and arriving work as for `n`/`p` (see `focus(by:)`).
    ///
    /// - Parameter end: The end to jump to.
    /// - Returns: The message if it was newly expanded (to be marked read).
    @discardableResult
    public func focus(end: ThreadEnd) async -> [MessageRow] {
        guard let arrival = moveFocus(end: end) else {
            return []
        }
        return await finishFocus(arrival)
    }

    /// The part of `focus(end:)` that waits for nothing.
    ///
    /// - Parameter end: The end to jump to.
    /// - Returns: Where the focus came to, for `finishFocus`; `nil` when it stayed.
    func moveFocus(end: ThreadEnd) -> FocusMove? {
        let count: Int = state.messages.count
        guard count > 0 else {
            return nil
        }
        switch end {
        case .first: return moveFocus(index: 0)
        case .last: return moveFocus(index: count - 1)
        }
    }

    /// Move the focus to the message at an index of the thread, as `n`/`p`
    /// do: the message left collapses again if they expanded it, the one
    /// arrived on expands (opening the "Older messages" row when it is folded).
    ///
    /// - Parameter target: The index in `state.messages` (oldest first); must be valid.
    /// - Returns: Where the focus came to, for `finishFocus`; `nil` when it stayed.
    private func moveFocus(index target: Int) -> FocusMove? {
        let messages: [ThreadMessage] = state.messages
        let current: Int = messages.firstIndex { $0.id == focusedID } ?? (messages.count - 1)
        guard target != current || focusedID == nil else {
            return nil
        }
        choices += 1
        if let left = focusedID, left == expandedOnArrival {
            update(left) { $0.isExpanded = false }
        }
        let arriving: ThreadMessage = messages[target]
        if foldedIDs.contains(arriving.id) {
            unfold()
        }
        let wasExpanded: Bool = state.messages.first { $0.id == arriving.id }?.isExpanded ?? false
        expandedOnArrival = wasExpanded ? nil : arriving.id
        showsFocus = true
        focusMoves += 1
        return beginOpen(arriving.id, focusing: true)
    }

    /// Carry out a link of a message's remote content note, then render the
    /// message again: Load once allows remote content for this message only,
    /// Block again takes that back, Always for this sender and Stop set or
    /// clear the sender's rule in the core (other shown messages from the same
    /// sender are rendered again too, and Stop also blocks this one). Always
    /// does nothing for a message that no rule applies to: a Retry can come
    /// after the message was decrypted.
    ///
    /// - Parameters:
    ///   - action: The link.
    ///   - id: The message.
    /// - Throws: `RimuError` when the sender's rule cannot be stored; nothing changes then.
    public func perform(_ action: RemoteContentAction, on id: UInt64) async throws {
        switch action {
        case .loadOnce:
            remoteAllowed.insert(id)
            await render(id, withDetails: false)
        case .blockAgain:
            remoteAllowed.remove(id)
            await render(id, withDetails: false)
        case .alwaysForSender:
            guard renderedBody(of: id)?.onlyOnRequest != true else {
                return
            }
            try await setSenderRule(for: id, always: true)
        case .stop:
            remoteAllowed.remove(id)
            try await setSenderRule(for: id, always: false)
        }
    }

    /// Store a sender's remote content rule and render that sender's shown messages again.
    ///
    /// - Parameters:
    ///   - id: The message whose sender it is.
    ///   - always: Whether the sender's remote content always loads.
    /// - Throws: `RimuError` from the core; also when the message has no known sender.
    private func setSenderRule(for id: UInt64, always: Bool) async throws {
        guard let sender = renderedSender(of: id), !sender.isEmpty else {
            throw RimuError.Invalid(message: "The sender of this message is unknown.")
        }
        let service: MailService = self.service
        try await Background.run { try service.setRemoteSender(address: sender, always: always) }
        await senderRuleChanged(sender, always: always)
    }

    /// Render again the shown messages from a sender whose remote content
    /// rule changed (here, or in Settings › Remote content). When the rule
    /// was removed, a "load once" of those messages is forgotten too.
    ///
    /// - Parameters:
    ///   - sender: The sender's lower-cased address.
    ///   - always: Whether the sender's remote content now always loads.
    public func senderRuleChanged(_ sender: String, always: Bool) async {
        let affected: [UInt64] = state.messages.filter { renderedSender(of: $0.id) == sender }.map(\.id)
        for message in affected {
            if !always {
                remoteAllowed.remove(message)
            }
            await render(message, withDetails: false)
        }
    }

    /// The sender address of a rendered message, as the core reported it.
    ///
    /// - Parameter id: The message.
    /// - Returns: The address, or `nil` when the message is not rendered.
    private func renderedSender(of id: UInt64) -> String? {
        renderedBody(of: id)?.sender
    }

    /// A message's body, as the core rendered it.
    ///
    /// - Parameter id: The message.
    /// - Returns: The body, or `nil` when the message is not rendered.
    private func renderedBody(of id: UInt64) -> RenderedBody? {
        guard case .loaded(let body) = state.messages.first(where: { $0.id == id })?.body else {
            return nil
        }
        return body
    }

    /// Reload the shown conversation after a background change, keeping what
    /// is expanded, rendered and focused: known messages take fresh flags,
    /// new ones are added collapsed, removed ones disappear.
    ///
    /// Nothing changes once something else was asked for (`show`, `clear`)
    /// or a later refresh is shown. While the conversation loads the
    /// refresh waits for it (`show` makes it and returns its messages).
    /// A conversation that has no messages any more stays on screen, with
    /// no newest message.
    ///
    /// What was folded stays folded (and what the user unfolded stays
    /// unfolded); a newly arrived unread message expands.
    ///
    /// The thread's outgoing rows are read with it: a delivered message
    /// leaves them as it arrives among the messages (collapsed, being read),
    /// in the same update. Development snapshots keep their sample state.
    ///
    /// - Parameters:
    ///   - row: The fresh list row (it may now stand for more messages).
    ///   - movedFrom: The conversation shown when that became part of the
    ///     row's; the reader then goes on with that one (`follow`).
    ///   - isSeen: Whether somebody looks at the conversation now; a newly
    ///     arrived unread message expands only then, so it stays unread else.
    ///     Asked when the message is about to expand and once its body is read.
    /// - Returns: The newly arrived messages it expanded (to be marked read).
    @discardableResult
    public func reloadThread(
        row: MessageRow, movedFrom: Int64? = nil, isSeen: @escaping @MainActor () -> Bool = { true }
    ) async -> [MessageRow] {
        let shown: Int64? = state.row?.threadId
        if !pinnedOutgoing, case .loading = state, shown == row.threadId || shown == movedFrom {
            openedFrom = openedFrom ?? row.mailboxId
            loadingMailbox = loadingMailbox ?? row.mailboxId
            refreshAfterLoad = (row, isSeen)
            return []
        }
        if !pinnedOutgoing, case .thread = state, shown != row.threadId, shown == movedFrom {
            follow(row)
        }
        guard !pinnedOutgoing, case .thread(let current, let old) = state, current.threadId == row.threadId else {
            return []
        }
        let load: Int = loads
        refreshes += 1
        let refresh: Int = refreshes
        openedFrom = openedFrom ?? row.mailboxId
        loadingMailbox = loadingMailbox ?? row.mailboxId
        var fresh: [MessageRow] = [row]
        var waiting: [OutboxEntry] = []
        if showsConversation {
            let service: MailService = self.service
            var read: ConversationQuery.Answer
            var query: ConversationQuery
            repeat {
                let asked: ConversationQuery = self.query(for: row)
                query = asked
                let answer: ConversationQuery.Answer?
                (answer, waiting) = await Background.value {
                    (try? asked.read(service), (try? service.threadOutgoing(threadId: row.threadId)) ?? [])
                }
                guard let answer, load == loads, refresh > shownRefresh, state.row?.threadId == row.threadId else {
                    return []
                }
                read = answer
            } while isDecided(since: query)
            shownRefresh = refresh
            decideMailbox(read)
            let loaded: [MessageRow] = read.messages
            guard !loaded.isEmpty else {
                // What is shown stays readable, but none of it is the latest.
                isPartial = true
                toExpand = []
                tellNewest()
                return []
            }
            isPartial = false
            if let missingID, loaded.contains(where: { $0.id == missingID }) {
                // The message the conversation was opened on can be shown now.
                return await show(
                    row, conversation: true, expanding: missingID, highlight: highlight, opening: .asBefore)
            }
            if let askedID, !loaded.contains(where: { $0.id == askedID }) {
                // It left the conversation: replies go to what is shown.
                self.askedID = nil
            }
            fresh = loaded
        } else if let same = old.first?.message, same.id == row.id {
            fresh = [row]
        }
        guard case .thread(let now, let latest) = state, now.threadId == row.threadId else {
            return []
        }
        let known: [UInt64: ThreadMessage] = Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0) })
        var arrivedUnread: [UInt64] = fresh.filter { known[$0.id] == nil && !$0.isRead }.map(\.id)
        if showsRowOnly, let askedID {
            // Opened on a message, which is expanded: the others stay collapsed or fold, as if this was read then.
            arrivedUnread = []
            foldedIDs = ThreadFolding.plan(
                fresh.map { ThreadFolding.Item(id: $0.id, isRead: $0.isRead) }, opened: askedID).folded
        }
        showsRowOnly = false
        let merged: [ThreadMessage] = fresh.map { message in
            guard var existing = known[message.id] else {
                return ThreadMessage(message: message, isExpanded: false, body: .notLoaded)
            }
            existing.message = message
            return existing
        }
        if let focusedID, !merged.contains(where: { $0.id == focusedID }) {
            self.focusedID = merged.last { $0.isExpanded }?.id
            expandedOnArrival = nil
        }
        let present: Set<UInt64> = Set(merged.map(\.id))
        foldedIDs = foldedIDs.filter(present.contains)
        // One update for both, so a delivered message replaces its outgoing
        // row in the same frame (no flash, no height jump).
        state = .thread(row, merged)
        if !pinnedOutgoing {
            outgoing = waiting
        }
        toExpand += arrivedUnread.map { WaitingMessage(id: $0, ifUnread: true, isSeen: isSeen) }
        return await expandWaiting(load)
    }

    /// Read the shown conversation's outgoing rows again (the regular tick,
    /// after a retry), leaving its messages as they are.
    public func reloadOutgoing() async {
        guard !pinnedOutgoing, showsConversation, case .thread(let row, _) = state else {
            return
        }
        let service: MailService = self.service
        let threadID: Int64 = row.threadId
        guard let loaded = try? await Background.run({ try service.threadOutgoing(threadId: threadID) }),
            state.row?.threadId == threadID
        else {
            return
        }
        if loaded != outgoing {
            outgoing = loaded
        }
    }

    /// Development snapshots only: show these outgoing rows (and append these
    /// messages collapsed, for the delivered state); later reloads keep them.
    ///
    /// - Parameters:
    ///   - entries: The outgoing rows.
    ///   - delivered: Messages to add as collapsed rows after the thread's own.
    func showOutgoingForSnapshot(_ entries: [OutboxEntry], delivered: [MessageRow] = []) {
        pinnedOutgoing = true
        outgoing = entries
        if case .thread(let row, let messages) = state, !delivered.isEmpty {
            state = .thread(row, messages + delivered.map { ThreadMessage(message: $0, isExpanded: false, body: .notLoaded) })
        }
    }

    /// Record that messages were marked read (or unread).
    ///
    /// - Parameters:
    ///   - ids: The messages.
    ///   - read: The new state.
    public func setRead(_ ids: [UInt64], read: Bool) {
        for id in ids {
            update(id) { $0.message.isRead = read }
        }
    }

    /// Whether every message of the shown conversation is read.
    public var allRead: Bool {
        state.messages.allSatisfy(\.message.isRead)
    }

    /// Update the list row (flags) shown without re-rendering; the matching
    /// message takes the row's star.
    ///
    /// - Parameter row: The fresh list row; ignored when another row is
    ///   shown, and when it belongs to another conversation by now
    ///   (`reloadThread` goes on with that one).
    public func refresh(_ row: MessageRow) {
        guard let shown = state.row, shown.id == row.id, shown.threadId == row.threadId else {
            return
        }
        switch state {
        case .empty:
            return
        case .loading:
            state = .loading(row)
        case .thread(_, var messages):
            if let index = messages.firstIndex(where: { $0.id == row.id }) {
                messages[index].message.isStarred = row.isStarred
            }
            state = .thread(row, messages)
        case .failed(_, let reason):
            state = .failed(row, reason)
        }
    }

    /// Go on with the conversation the shown one became part of. The quick
    /// reply goes with it and keeps its message, text and recipients. Which
    /// message is the newest is not known until that conversation is read.
    ///
    /// - Parameter row: A row of that conversation.
    private func follow(_ row: MessageRow) {
        guard case .thread(let current, let messages) = state else {
            return
        }
        isPartial = true
        if quickReply?.threadID == current.threadId {
            quickReply?.threadID = row.threadId
        }
        state = .thread(row, messages)
    }

    /// The row the conversation is known by: that of a refresh that waits
    /// for the load, else the one shown.
    var knownRow: MessageRow? {
        refreshAfterLoad?.row ?? state.row
    }

    /// Forget the quick reply, saving its draft first when it is worth keeping.
    public func dropQuickReply() {
        guard let old = quickReply else {
            return
        }
        quickReply = nil
        old.compose.beginClose()
    }

    /// Count that the conversation was opened here again, before it is known
    /// what of it is to be loaded.
    func noteChoice() {
        choices += 1
    }

    /// Show nothing.
    ///
    /// - Parameter isChoice: Whether somebody left the conversation
    ///   (`choices`); `false` when it went by itself.
    public func clear(isChoice: Bool = true) {
        dropQuickReply()
        loads += 1
        choices += isChoice ? 1 : 0
        toExpand = []
        refreshAfterLoad = nil
        isPartial = false
        showsRowOnly = false
        state = .empty
        openedFrom = nil
        undecidedHit = nil
        askedID = nil
        highlight = nil
        outgoing = []
        trackersPopover = nil
        whyPopover = nil
        remoteContentPopover = nil
        signingPopover = nil
        encryptionPopover = nil
        unsubscribePopover = nil
        translationMenu = nil
        inviteMenu = nil
        messageMenu = nil
        linkHover.clear()
        focusedID = nil
        showsFocus = false
        expandedOnArrival = nil
        foldedIDs = []
    }

    /// The search the conversation was opened from has ended (cleared or
    /// replaced): drop its highlights, rendering again the bodies that had
    /// words marked. Does nothing without highlights.
    public func endHighlight() async {
        guard let ended = highlight else {
            return
        }
        highlight = nil
        guard !ended.body.isEmpty else {
            return
        }
        for message in state.messages {
            if case .loaded = message.body {
                await render(message.id, withDetails: false)
            }
        }
    }

    /// Change one message of the shown thread.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - change: The change.
    private func update(_ id: UInt64, _ change: (inout ThreadMessage) -> Void) {
        guard case .thread(let row, var messages) = state, let index = messages.firstIndex(where: { $0.id == id }) else {
            return
        }
        change(&messages[index])
        state = .thread(row, messages)
    }

    /// Development aid: give a shown message a signing status in memory, for
    /// photographing signed mail (see `SigningSnapshotSample`).
    ///
    /// - Parameters:
    ///   - status: The status to show.
    ///   - id: The message; nothing happens unless its details are loaded.
    func showSigningSample(_ status: SigningStatus, for id: UInt64) {
        update(id) { message in
            message.details?.signing = status
        }
    }

    /// Development aid: give a shown message an encryption status in memory,
    /// for photographing encrypted mail (see `EncryptionSnapshotSample`).
    ///
    /// - Parameters:
    ///   - status: The status to show.
    ///   - id: The message; nothing happens unless its details are loaded.
    func showEncryptionSample(_ status: EncryptionStatus, for id: UInt64) {
        update(id) { message in
            message.details?.encryption = status
        }
    }

    /// Render a message (and load its details) off the main thread and publish
    /// the result if the same conversation is still shown. The quoted earlier
    /// messages of the levels the user wants shown are opened
    /// (`QuoteFolding`); the rest stay folded. A details failure
    /// does not fail the body.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - withDetails: Whether to load the header details too.
    private func render(_ id: UInt64, withDetails: Bool) async {
        let load: Int = loads
        update(id) { $0.body = .loading }
        do {
            let result: RenderResult = try await rendered(id, withDetails: withDetails)
            guard loads == result.load else {
                return
            }
            publish(result, for: id, withDetails: withDetails)
        } catch {
            guard loads == load else {
                return
            }
            // A translation that cannot be made must not hide the message:
            // show the original instead.
            // That covers a message translated only because its language
            // is always translated, so the first failure of any message is
            // tried once more as the original while such languages exist.
            let wasTranslated: Bool = translatedIDs.remove(id) != nil
            let firstFailure: Bool = originalIDs.insert(id).inserted
            if wasTranslated || (firstFailure && !alwaysTranslated().isEmpty) {
                await render(id, withDetails: withDetails)
                return
            }
            update(id) { $0.body = .failed(ErrorText.describe(error)) }
        }
    }

    /// What one render produced.
    private struct RenderResult: Sendable {
        /// The load that was shown when the render started (`loads`). A
        /// refresh keeps it, though the conversation's row may be another.
        let load: Int
        /// The document.
        let body: RenderedBody
        /// The header details, when asked for.
        let details: MessageDetailsInfo?
        /// The translated subject, for a translated render.
        let subject: String?
        /// What can be translated of the message.
        let translatable: TranslatableMessage?
        /// The language it was translated into, for a translated render.
        let translatedInto: String?
    }

    /// Render a message off the main thread: translated when it is one of
    /// `translatedIDs` or its language is always translated (and it is not
    /// one of `originalIDs`), with the search's words marked, the wanted quote
    /// levels open, simplified when `simplifies` says so, and its language
    /// looked at.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - withDetails: Whether to load the header details too.
    /// - Returns: What was rendered.
    /// - Throws: The core's error.
    private func rendered(_ id: UInt64, withDetails: Bool) async throws -> RenderResult {
        let service: MailService = self.service
        let allowRemote: Bool = remoteAllowed.contains(id)
        let load: Int = loads
        let terms: [String] = highlight?.body ?? []
        let shown: ShownQuotes = shownQuotes()
        let target: String? = translationTarget()
        let asked: Bool = translatedIDs.contains(id)
        let always: [String] = originalIDs.contains(id) ? [] : alwaysTranslated()
        let layout: MessageLayout = simplifies(id) ? .simplified : .asSent
        return try await Background.run {
            let translatable: TranslatableMessage? = target.flatMap { target in
                guard let language = try? service.messageLanguage(messageId: id), language != target,
                    let need = try? service.translationNeed(from: language, to: target)
                else {
                    return nil
                }
                return TranslatableMessage(language: language, downloadBytes: need.downloadBytes)
            }
            var body: RenderedBody
            var subject: String?
            // Translated when the user asked for it, or when its language is
            // always translated and its models are on this Mac.
            let translated: Bool =
                asked || translatable.map { always.contains($0.language) && $0.downloadBytes == 0 } == true
            if translated, let target, let translatable {
                let result: TranslatedBody = try service.renderMessageTranslated(
                    messageId: id, allowRemote: allowRemote, terms: terms, from: translatable.language, to: target,
                    layout: layout)
                body = result.body
                subject = result.subject
            } else {
                switch layout {
                case .asSent:
                    body =
                        terms.isEmpty
                        ? try service.renderMessage(messageId: id, allowRemote: allowRemote)
                        : try service.renderMessageHighlighted(messageId: id, allowRemote: allowRemote, terms: terms)
                case .simplified:
                    body = try service.renderMessageLaidOut(
                        messageId: id, allowRemote: allowRemote, terms: terms, layout: layout)
                }
            }
            body.document = QuoteFolding.showing(shown, in: body.document)
            let details: MessageDetailsInfo? = withDetails ? try? service.messageDetails(messageId: id) : nil
            return RenderResult(
                load: load, body: body, details: details, subject: subject, translatable: translatable,
                translatedInto: subject == nil ? nil : target)
        }
    }

    /// Show what a render produced.
    ///
    /// - Parameters:
    ///   - result: The render.
    ///   - id: The message.
    ///   - withDetails: Whether the details were asked for.
    private func publish(_ result: RenderResult, for id: UInt64, withDetails: Bool) {
        if result.subject != nil {
            translatedIDs.insert(id)
        }
        update(id) { message in
            message.body = .loaded(result.body)
            message.translatable = result.translatable
            message.translation = result.subject.map { .translated(subject: $0) } ?? .original
            message.translatedInto = result.translatedInto
            if withDetails {
                message.details = result.details
            }
        }
    }

    /// Render a loaded message again, keeping what is on screen until the
    /// new document is there: after its "Simplify" / "Show Original" button
    /// or the Reading preference changed how it is shown. A message that is
    /// not loaded, or is loading, is left alone (its render reads the
    /// current choice).
    ///
    /// - Parameter id: The message.
    public func renderAgain(_ id: UInt64) async {
        guard let message: ThreadMessage = state.messages.first(where: { $0.id == id }), case .loaded = message.body
        else {
            return
        }
        guard let result: RenderResult = try? await rendered(id, withDetails: false), loads == result.load
        else {
            return
        }
        publish(result, for: id, withDetails: false)
    }

    /// Read loaded messages again, header details too, keeping what is on
    /// screen until the new document is there: a key or certificate was
    /// added, which may open them or check their signature.
    ///
    /// - Parameter matches: Which messages, by their details.
    func readAgain(where matches: (MessageDetailsInfo) -> Bool) async {
        let affected: [UInt64] = state.messages.filter { message in
            guard case .loaded = message.body, let details = message.details else {
                return false
            }
            return matches(details)
        }.map(\.id)
        for id in affected {
            guard let result: RenderResult = try? await rendered(id, withDetails: true), loads == result.load else {
                continue
            }
            publish(result, for: id, withDetails: true)
        }
    }

    /// Show a message translated (the note's "Translate"). The original
    /// stays on screen while the translation is made.
    ///
    /// - Parameter id: The message.
    /// - Throws: The core's error when the translation could not be made;
    ///   the message then stays as it was written.
    public func translate(_ id: UInt64) async throws {
        originalIDs.remove(id)
        translatedIDs.insert(id)
        update(id) { $0.translation = .translating }
        do {
            let result: RenderResult = try await rendered(id, withDetails: false)
            guard loads == result.load else {
                return
            }
            if result.subject == nil {
                translatedIDs.remove(id)
            }
            publish(result, for: id, withDetails: false)
        } catch {
            translatedIDs.remove(id)
            update(id) { $0.translation = .original }
            throw error
        }
    }

    /// Development snapshots only: show a message's note as "Translating".
    ///
    /// - Parameter id: The message.
    func showTranslatingForSnapshot(_ id: UInt64) {
        update(id) { $0.translation = .translating }
    }

    /// Show a translated message as it was written (the note's "Show original").
    ///
    /// - Parameter id: The message.
    public func showOriginal(_ id: UInt64) async {
        originalIDs.insert(id)
        translatedIDs.remove(id)
        await render(id, withDetails: false)
    }

    /// The models of a language were downloaded or removed: look again at
    /// what the shown messages in that language need.
    ///
    /// - Parameters:
    ///   - language: The language.
    ///   - downloadBytes: What translating it needs now.
    public func translationNeedChanged(language: String, downloadBytes: UInt64) {
        for message in state.messages where message.translatable?.language == language {
            update(message.id) { $0.translatable = TranslatableMessage(language: language, downloadBytes: downloadBytes) }
        }
    }
}
