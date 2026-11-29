import Foundation
import Observation
import ShideCore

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

    /// The message id.
    public var id: UInt64 { message.id }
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
    public private(set) var state: ReaderState = .empty
    /// The message `n`/`p` move from and replies go to.
    public private(set) var focusedID: UInt64?
    /// The only message shown while a mail tab is in its single-message state
    /// (the others are summarised by the "Older messages" row); `nil` when the
    /// whole conversation is shown, as always in the mailbox tab.
    public private(set) var singleMessageID: UInt64?
    /// Messages the user loaded remote content for once ("Load once"), this session only.
    public private(set) var remoteAllowed: Set<UInt64> = []
    /// Whether the shown row stands for a conversation.
    @ObservationIgnored private var showsConversation: Bool = false

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create a model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// Loads inline images for the web view's `shide-cid:` handler, off the main thread.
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

    /// Whether only one message of the conversation is shown (a mail tab before "Show thread").
    public var isSingleMessage: Bool {
        singleMessageID != nil
    }

    /// The messages on screen, oldest first: all of them, or only the single message.
    public var visibleMessages: [ThreadMessage] {
        guard let singleMessageID else {
            return state.messages
        }
        return state.messages.filter { $0.id == singleMessageID }
    }

    /// The messages of the conversation not on screen in the single-message
    /// state, oldest first; empty when the whole conversation is shown.
    public var hiddenMessages: [MessageRow] {
        guard let singleMessageID else {
            return []
        }
        return state.messages.filter { $0.id != singleMessageID }.map(\.message)
    }

    /// Show the whole conversation ("Show thread"); nothing more is expanded or marked read.
    public func showThread() {
        singleMessageID = nil
    }

    /// Header details of the focused message, once loaded.
    public var details: MessageDetailsInfo? {
        state.messages.first { $0.id == focusedID }?.details
    }

    /// The message replies go to: the newest expanded message.
    public var replyTargetID: UInt64? {
        state.messages.last { $0.isExpanded }?.id ?? state.row?.id
    }

    /// Open a list row: load its conversation (when `conversation` and it has
    /// more than one message, or a message to expand is given) and expand
    /// that message, else the first unread, else the newest.
    ///
    /// - Parameters:
    ///   - row: The list row.
    ///   - conversation: Whether to show the row's conversation.
    ///   - target: A message of the conversation to expand (a search hit
    ///     opened with its conversation); `nil` for the default choice.
    ///   - singleMessage: Whether to show only the expanded message (a mail
    ///     tab's first state) until `showThread()`.
    /// - Returns: The messages expanded (to be marked read).
    @discardableResult
    public func show(
        _ row: MessageRow, conversation: Bool, expanding target: UInt64? = nil, singleMessage: Bool = false
    ) async -> [MessageRow] {
        state = .loading(row)
        focusedID = nil
        singleMessageID = nil
        showsConversation = conversation
        var messages: [MessageRow] = [row]
        if conversation && (row.threadCount > 1 || target != nil) {
            let service: MailService = self.service
            let threadID: Int64 = row.threadId
            if let loaded = try? await Background.run({ try service.threadMessages(threadId: threadID) }), !loaded.isEmpty {
                messages = loaded
            }
            guard state.row?.id == row.id else {
                return []
            }
        }
        let chosen: MessageRow? = target.flatMap { id in messages.first { $0.id == id } }
        let expanded: MessageRow = chosen ?? messages.first { !$0.isRead } ?? messages[messages.count - 1]
        singleMessageID = singleMessage ? expanded.id : nil
        state = .thread(row, messages.map { ThreadMessage(message: $0, isExpanded: false, body: .notLoaded) })
        return await expand(expanded.id)
    }

    /// Expand a message (rendering it if needed) and focus it.
    ///
    /// - Parameter id: The message.
    /// - Returns: The message if it was newly expanded, else nothing.
    @discardableResult
    public func expand(_ id: UInt64) async -> [MessageRow] {
        guard let index = state.messages.firstIndex(where: { $0.id == id }) else {
            return []
        }
        focusedID = id
        let wasExpanded: Bool = state.messages[index].isExpanded
        update(id) { $0.isExpanded = true }
        if case .notLoaded = state.messages[index].body {
            await render(id, withDetails: true)
        }
        return wasExpanded ? [] : state.messages.filter { $0.id == id }.map(\.message)
    }

    /// Expand a collapsed message, or collapse an expanded one (a click on its header).
    ///
    /// - Parameter id: The message.
    /// - Returns: The message if it was newly expanded.
    @discardableResult
    public func toggle(_ id: UInt64) async -> [MessageRow] {
        guard let message = state.messages.first(where: { $0.id == id }) else {
            return []
        }
        if message.isExpanded {
            update(id) { $0.isExpanded = false }
            if focusedID == id {
                focusedID = state.messages.last { $0.isExpanded }?.id
            }
            return []
        }
        return await expand(id)
    }

    /// Move the focus to the next or previous message of the thread (`n`/`p`),
    /// expanding it; stops at the ends. Only the messages on screen count, so
    /// in the single-message state it does nothing.
    ///
    /// - Parameter delta: Steps; positive moves to newer messages.
    /// - Returns: The message if it was newly expanded.
    @discardableResult
    public func focus(by delta: Int) async -> [MessageRow] {
        let messages: [ThreadMessage] = visibleMessages
        guard !messages.isEmpty else {
            return []
        }
        let current: Int = messages.firstIndex { $0.id == focusedID } ?? (messages.count - 1)
        let target: Int = min(max(current + delta, 0), messages.count - 1)
        guard target != current || focusedID == nil else {
            return []
        }
        return await expand(messages[target].id)
    }

    /// Carry out a link of a message's remote content note, then render the
    /// message again: Load once allows remote content for this message only,
    /// Block again takes that back, Always for this sender and Stop set or
    /// clear the sender's rule in the core (other shown messages from the same
    /// sender are rendered again too, and Stop also blocks this one).
    ///
    /// - Parameters:
    ///   - action: The link.
    ///   - id: The message.
    /// - Throws: `ShideError` when the sender's rule cannot be stored; nothing changes then.
    public func perform(_ action: RemoteContentAction, on id: UInt64) async throws {
        switch action {
        case .loadOnce:
            remoteAllowed.insert(id)
            await render(id, withDetails: false)
        case .blockAgain:
            remoteAllowed.remove(id)
            await render(id, withDetails: false)
        case .alwaysForSender:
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
    /// - Throws: `ShideError` from the core; also when the message has no known sender.
    private func setSenderRule(for id: UInt64, always: Bool) async throws {
        guard let sender = renderedSender(of: id), !sender.isEmpty else {
            throw ShideError.Invalid(message: "The sender of this message is unknown.")
        }
        let service: MailService = self.service
        try await Background.run { try service.setRemoteSender(address: sender, always: always) }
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
        guard case .loaded(let body) = state.messages.first(where: { $0.id == id })?.body else {
            return nil
        }
        return body.sender
    }

    /// Reload the shown conversation after a background change, keeping what
    /// is expanded, rendered and focused: known messages take fresh flags,
    /// new ones are added collapsed, removed ones disappear.
    ///
    /// - Parameter row: The fresh list row (it may now stand for more messages).
    public func reloadThread(row: MessageRow) async {
        guard case .thread(let current, let old) = state, current.threadId == row.threadId else {
            return
        }
        var fresh: [MessageRow] = [row]
        if showsConversation {
            let service: MailService = self.service
            let threadID: Int64 = row.threadId
            guard let loaded = try? await Background.run({ try service.threadMessages(threadId: threadID) }),
                !loaded.isEmpty
            else {
                return
            }
            fresh = loaded
        } else if let same = old.first?.message, same.id == row.id {
            fresh = [row]
        }
        guard case .thread(let now, let latest) = state, now.threadId == row.threadId else {
            return
        }
        let known: [UInt64: ThreadMessage] = Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0) })
        let merged: [ThreadMessage] = fresh.map { message in
            guard var existing = known[message.id] else {
                return ThreadMessage(message: message, isExpanded: false, body: .notLoaded)
            }
            existing.message = message
            return existing
        }
        if let focusedID, !merged.contains(where: { $0.id == focusedID }) {
            self.focusedID = merged.last { $0.isExpanded }?.id
        }
        if let singleMessageID, !merged.contains(where: { $0.id == singleMessageID }) {
            // The single message is gone: show what is left of the conversation.
            self.singleMessageID = nil
        }
        state = .thread(row, merged)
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
    /// - Parameter row: The fresh list row; ignored when another row is shown.
    public func refresh(_ row: MessageRow) {
        switch state {
        case .empty:
            return
        case .loading(let current):
            if current.id == row.id { state = .loading(row) }
        case .thread(let current, var messages):
            guard current.id == row.id else { return }
            if let index = messages.firstIndex(where: { $0.id == row.id }) {
                messages[index].message.isStarred = row.isStarred
            }
            state = .thread(row, messages)
        case .failed(let current, let reason):
            if current.id == row.id { state = .failed(row, reason) }
        }
    }

    /// Show nothing.
    public func clear() {
        state = .empty
        focusedID = nil
        singleMessageID = nil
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

    /// Render a message (and load its details) off the main thread and publish
    /// the result if the same conversation is still shown. A details failure
    /// does not fail the body.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - withDetails: Whether to load the header details too.
    private func render(_ id: UInt64, withDetails: Bool) async {
        let service: MailService = self.service
        let allowRemote: Bool = remoteAllowed.contains(id)
        let shownRow: UInt64? = state.row?.id
        update(id) { $0.body = .loading }
        do {
            let (body, details): (RenderedBody, MessageDetailsInfo?) = try await Background.run {
                let body: RenderedBody = try service.renderMessage(messageId: id, allowRemote: allowRemote)
                let details: MessageDetailsInfo? = withDetails ? try? service.messageDetails(messageId: id) : nil
                return (body, details)
            }
            guard state.row?.id == shownRow else {
                return
            }
            update(id) { message in
                message.body = .loaded(body)
                if withDetails {
                    message.details = details
                }
            }
        } catch {
            guard state.row?.id == shownRow else {
                return
            }
            update(id) { $0.body = .failed(ErrorText.describe(error)) }
        }
    }
}
