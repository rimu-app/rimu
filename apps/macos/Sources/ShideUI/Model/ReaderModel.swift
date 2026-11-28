import Foundation
import Observation
import ShideCore

/// What the reading pane shows.
public enum ReaderState: Equatable, Sendable {
    /// No message selected.
    case empty
    /// The body is being rendered.
    case loading(MessageRow)
    /// The body is ready.
    case loaded(MessageRow, RenderedBody)
    /// Rendering failed, with a short reason.
    case failed(MessageRow, String)

    /// The message shown, if any.
    public var row: MessageRow? {
        switch self {
        case .empty:
            return nil
        case .loading(let row), .loaded(let row, _), .failed(let row, _):
            return row
        }
    }
}

/// Renders the open message and remembers which messages may load remote content.
@MainActor
@Observable
public final class ReaderModel {
    /// What the pane shows.
    public private(set) var state: ReaderState = .empty
    /// Messages the user allowed to load remote content, this session only.
    public private(set) var remoteAllowed: Set<UInt64> = []
    /// Header details (people, attachments) of the shown message, once loaded;
    /// `nil` while loading or when they could not be read.
    public private(set) var details: MessageDetailsInfo?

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
            try await Background.run { try service.inlineImage(messageId: messageID, contentId: contentID) }
        }
    }

    /// Render a message and show it; a later call wins over an earlier one.
    ///
    /// - Parameter row: The message.
    public func show(_ row: MessageRow) async {
        state = .loading(row)
        details = nil
        await render(row, withDetails: true)
    }

    /// Allow remote content for the shown message and render it again.
    public func loadRemoteContent() async {
        guard let row = state.row else {
            return
        }
        remoteAllowed.insert(row.id)
        await render(row, withDetails: false)
    }

    /// Update the header data (flags) of the shown message without re-rendering.
    ///
    /// - Parameter row: The fresh row; ignored when another message is shown.
    public func refresh(_ row: MessageRow) {
        switch state {
        case .empty:
            return
        case .loading(let current):
            if current.id == row.id { state = .loading(row) }
        case .loaded(let current, let body):
            if current.id == row.id { state = .loaded(row, body) }
        case .failed(let current, let reason):
            if current.id == row.id { state = .failed(row, reason) }
        }
    }

    /// Show nothing.
    public func clear() {
        state = .empty
        details = nil
    }

    /// Render a message (and load its details) off the main thread and publish
    /// the result if it is still wanted. A details failure does not fail the body.
    ///
    /// - Parameters:
    ///   - row: The message.
    ///   - withDetails: Whether to load the header details too.
    private func render(_ row: MessageRow, withDetails: Bool) async {
        let service: MailService = self.service
        let allowRemote: Bool = remoteAllowed.contains(row.id)
        let id: UInt64 = row.id
        do {
            let (body, loadedDetails): (RenderedBody, MessageDetailsInfo?) = try await Background.run {
                let body: RenderedBody = try service.renderMessage(messageId: id, allowRemote: allowRemote)
                let details: MessageDetailsInfo? = withDetails ? try? service.messageDetails(messageId: id) : nil
                return (body, details)
            }
            guard state.row?.id == id else {
                return
            }
            if withDetails {
                details = loadedDetails
            }
            state = .loaded(state.row ?? row, body)
        } catch {
            guard state.row?.id == id else {
                return
            }
            state = .failed(state.row ?? row, ErrorText.describe(error))
        }
    }
}
