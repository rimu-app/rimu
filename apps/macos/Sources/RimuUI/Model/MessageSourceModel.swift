import Foundation
import Observation
import RimuCore

/// The two views of the message source window (Figma "37 · Save message
/// and show original").
public enum MessageSourceView: String, CaseIterable, Equatable, Sendable {
    /// One row per header.
    case headers
    /// The message as it was delivered.
    case raw

    /// The view's name on the switch.
    public var title: String {
        switch self {
        case .headers: return "Headers"
        case .raw: return "Raw Message"
        }
    }
}

/// What a message source window has to show.
public enum MessageSourceContent: Equatable, Sendable {
    /// Being read from the core.
    case loading
    /// The headers in order and the raw message (its first megabyte when it is larger).
    case loaded(headers: [SourceHeader], raw: RawMessageText)
    /// Reading failed, with a short reason.
    case failed(String)
}

/// One message source window: a message's headers and its raw text, and
/// which of the two is showing.
@MainActor
@Observable
public final class MessageSourceModel: Identifiable {
    /// The window id.
    public let id: UUID = UUID()
    /// The message.
    public let messageID: UInt64
    /// The window's title: the message's subject as lists show it.
    public let title: String
    /// The message's subject as it is written, for the name of a saved file.
    public let subject: String
    /// The view showing.
    public var view: MessageSourceView
    /// The headers and the raw message, once read.
    public private(set) var content: MessageSourceContent = .loading

    /// The mail core.
    @ObservationIgnored private let service: MessageSourceService

    /// Create a window's model; call `load()` to fill it.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - title: Its subject as lists show it.
    ///   - subject: Its subject as it is written (possibly empty).
    ///   - view: The view to open on.
    ///   - service: The mail core.
    public init(
        messageID: UInt64, title: String, subject: String, view: MessageSourceView, service: MessageSourceService
    ) {
        self.messageID = messageID
        self.title = title
        self.subject = subject
        self.view = view
        self.service = service
    }

    /// Read the headers and the raw message off the main thread. Only the
    /// first megabyte of the raw message is kept for showing.
    public func load() async {
        let service: MessageSourceService = self.service
        let id: UInt64 = messageID
        do {
            content = try await Background.run {
                let headers: [SourceHeader] = try service.messageHeaders(messageId: id)
                let raw: RawMessageText = RawMessageText(data: try service.rawMessage(messageId: id))
                return MessageSourceContent.loaded(headers: headers, raw: raw)
            }
        } catch {
            content = .failed(ErrorText.describe(error))
        }
    }

    /// The caption after the switch: the header count on Headers, the
    /// message's size on Raw Message; empty until the message is read.
    public var caption: String {
        switch content {
        case .loading, .failed:
            return ""
        case .loaded(let headers, let raw):
            switch view {
            case .headers:
                return MessageSourceText.headersCaption(count: headers.count)
            case .raw:
                return MessageSourceText.rawCaption(size: AttachmentFormatting.size(UInt64(raw.totalBytes)))
            }
        }
    }

    /// The line above a raw message of which only the start is shown;
    /// `nil` on Headers and for a message shown whole.
    public var cutNotice: String? {
        guard view == .raw, case .loaded(_, let raw) = content, raw.isCut else {
            return nil
        }
        return MessageSourceText.cutNotice(
            shown: AttachmentFormatting.size(UInt64(raw.shownBytes)), total: AttachmentFormatting.size(UInt64(raw.totalBytes)))
    }

    /// What Copy puts on the pasteboard: the showing view as text (Headers
    /// as "Name: value" lines, Raw Message as shown); `nil` until the
    /// message is read.
    public var copyText: String? {
        guard case .loaded(let headers, let raw) = content else {
            return nil
        }
        switch view {
        case .headers:
            return MessageSourceText.headersText(headers)
        case .raw:
            return raw.text
        }
    }
}

/// Keeps the open message source windows and asks the UI to open them.
///
/// Windows can only be opened from a view, so the center queues requests
/// that the main window carries out (as `MessageWindowCenter` does).
/// `focused` is the source window with the keyboard: Save Message…, Show
/// Headers and Show Raw Message act on it while it is set.
@MainActor
@Observable
public final class MessageSourceCenter {
    /// The open windows, in opening order.
    public private(set) var windows: [MessageSourceModel] = []
    /// Windows waiting to be opened or brought forward by the view.
    public private(set) var pendingOpen: [UUID] = []
    /// The source window that has the keyboard, if one has.
    public private(set) var focused: MessageSourceModel?

    /// Create a center with no windows.
    public init() {}

    /// The model of a window.
    ///
    /// - Parameter id: The window id.
    /// - Returns: The model, or `nil` when it is gone (closed, or a window restored at launch).
    public func window(for id: UUID) -> MessageSourceModel? {
        windows.first { $0.id == id }
    }

    /// Show a message's source: its open window switches to the asked view
    /// and comes to the front, else a new window opens on that view.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - title: Its subject as lists show it.
    ///   - subject: Its subject as it is written.
    ///   - view: The view to show.
    ///   - service: The mail core.
    /// - Returns: The window's model and whether it is new (a new one still has to be loaded).
    @discardableResult
    public func open(
        messageID: UInt64, title: String, subject: String, view: MessageSourceView, service: MessageSourceService
    ) -> (window: MessageSourceModel, isNew: Bool) {
        if let existing = windows.first(where: { $0.messageID == messageID }) {
            existing.view = view
            requestWindow(existing.id)
            return (existing, false)
        }
        let window: MessageSourceModel = MessageSourceModel(
            messageID: messageID, title: title, subject: subject, view: view, service: service)
        windows.append(window)
        requestWindow(window.id)
        return (window, true)
    }

    /// Ask for a registered window: it opens, or comes to the front when it is open.
    ///
    /// - Parameter id: The window id.
    public func requestWindow(_ id: UUID) {
        guard window(for: id) != nil, !pendingOpen.contains(id) else {
            return
        }
        pendingOpen.append(id)
    }

    /// Hand the queued window requests to the view and clear them.
    ///
    /// - Returns: The window ids to open, oldest first.
    public func takePendingOpen() -> [UUID] {
        let pending: [UUID] = pendingOpen
        pendingOpen = []
        return pending
    }

    /// Forget a window that closed, and its keyboard focus.
    ///
    /// - Parameter id: The window id.
    public func windowClosed(_ id: UUID) {
        windows.removeAll { $0.id == id }
        pendingOpen.removeAll { $0 == id }
        if focused?.id == id {
            focused = nil
        }
    }

    /// A source window got the keyboard.
    ///
    /// - Parameter id: The window id; ignored when the window is gone.
    public func focus(_ id: UUID) {
        guard let window = window(for: id) else {
            return
        }
        focused = window
    }

    /// A source window lost the keyboard; only clears the focus when it is still that window's.
    ///
    /// - Parameter id: The window id.
    public func blur(_ id: UUID) {
        if focused?.id == id {
            focused = nil
        }
    }
}
