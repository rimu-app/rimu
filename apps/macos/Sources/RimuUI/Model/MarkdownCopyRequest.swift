import Foundation

/// One request to copy as Markdown, made when its key is pressed or its line
/// is chosen. The copy may begin later, once its conversation is read.
struct MarkdownCopyRequest: Equatable, Sendable {
    /// Its place among the requests: a later one has a higher number.
    let number: Int
    /// The clipboard's change count when it was made.
    let clipboard: Int

    /// The request the current task carries out; `nil` for a command that
    /// runs as soon as it is given.
    @TaskLocal static var given: MarkdownCopyRequest?
}

/// The requests to copy as Markdown so far: only the last one that began
/// reaches the clipboard, and none replaces what was copied since by hand.
struct MarkdownCopies: Equatable, Sendable {
    /// The requests made.
    private var made: Int = 0
    /// The last request that began, also one that then failed.
    private var begun: Int = 0
    /// The clipboard's change count after the last copy made here.
    private var written: Int?

    /// Make a request.
    ///
    /// - Parameter clipboard: The clipboard's change count now.
    /// - Returns: The request.
    mutating func request(clipboard: Int) -> MarkdownCopyRequest {
        made += 1
        return MarkdownCopyRequest(number: made, clipboard: clipboard)
    }

    /// Begin a request, which ends those made before it.
    ///
    /// - Parameter request: The request.
    /// - Returns: `false` when a later one began already.
    mutating func begin(_ request: MarkdownCopyRequest) -> Bool {
        guard request.number >= begun else {
            return false
        }
        begun = request.number
        return true
    }

    /// Whether no later request began since.
    ///
    /// - Parameter request: The request.
    /// - Returns: `true` while it is the last one.
    func isLast(_ request: MarkdownCopyRequest) -> Bool {
        request.number == begun
    }

    /// Whether something was copied by hand, here or in another app, after a
    /// request was made. An earlier request that ended meanwhile does not count.
    ///
    /// - Parameters:
    ///   - request: The request.
    ///   - clipboard: The clipboard's change count now.
    /// - Returns: `true` when the clipboard has something newer.
    func isOutdated(_ request: MarkdownCopyRequest, clipboard: Int) -> Bool {
        clipboard != request.clipboard && clipboard != written
    }

    /// Note that a copy was put on the clipboard.
    ///
    /// - Parameter clipboard: The clipboard's change count after it.
    mutating func noteWritten(clipboard: Int) {
        written = clipboard
    }
}

extension MailCommand {
    /// Whether the command copies mail as Markdown.
    var copiesMarkdown: Bool {
        self == .copyMessageMarkdown || self == .copyConversationMarkdown
    }
}
