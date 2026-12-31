import Foundation
import RimuCore

/// How a message is shown, which decides what of it is copied as Markdown.
struct MarkdownView: Equatable, Sendable {
    /// Its layout.
    let layout: MessageLayout
    /// Whether its remote content was loaded at the reader's request.
    let allowRemote: Bool
    /// The words of the search that are marked in it.
    let terms: [String]
    /// The quoted earlier messages that are open.
    let quotes: MarkdownQuotes
}

extension ReaderModel {
    /// Note which quoted earlier messages are open in a body on screen.
    ///
    /// - Parameters:
    ///   - open: Their places among the body's folded quotes; `nil` when
    ///     they are as the document has them, or the body left the screen.
    ///   - id: The message.
    func noteOpenQuotes(_ open: [Int]?, in id: UInt64) {
        openQuotes[id] = open
    }

    /// How a message is shown now, or would be when it is expanded.
    ///
    /// - Parameter id: The message.
    /// - Returns: The layout, the remote content, the marked words and the open quotes.
    func markdownView(of id: UInt64) -> MarkdownView {
        let body: BodyState = state.messages.first { $0.id == id }?.body ?? .notLoaded
        let layout: MessageLayout
        let quotes: MarkdownQuotes
        switch body {
        case .loaded(let rendered):
            layout = rendered.simplified ? .simplified : .asSent
            let open: [Int] = openQuotes[id] ?? QuoteFolding.openQuotes(in: rendered.document)
            quotes = .open(places: open.compactMap(UInt32.init(exactly:)))
        case .notLoaded, .loading, .failed:
            layout = simplifies(id) ? .simplified : .asSent
            quotes = .levels(count: shownQuotes().levels)
        }
        return MarkdownView(
            layout: layout, allowRemote: remoteAllowed.contains(id), terms: highlight?.body ?? [], quotes: quotes)
    }
}
