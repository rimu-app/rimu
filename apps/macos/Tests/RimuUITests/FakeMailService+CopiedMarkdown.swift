import Foundation
import RimuCore

@testable import RimuUI

/// The "Copy as Markdown" calls of the in-memory `MailService`. Calls are
/// kept here and not in the fake's call log, so tests that compare that log
/// are not affected.
final class FakeCopiedMarkdownStore: @unchecked Sendable {
    /// One call.
    struct Call: Equatable {
        /// The messages of the conversation, in the order given.
        let messages: [MarkdownMessage]
        /// What was to be copied.
        let scope: MarkdownScope
    }

    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The calls so far.
    private var received: [Call] = []
    /// How many calls ran on the main thread.
    private var mainThread: Int = 0
    /// How many messages the next results say are encrypted.
    private var encrypted: UInt32 = 0
    /// The error the calls throw, if set.
    private var failure: RimuError?
    /// What the next call waits for, if set.
    private var held: HeldCall?

    /// The calls so far.
    var calls: [Call] {
        lock.withLock { received }
    }

    /// How many calls ran on the main thread.
    var mainThreadCalls: Int {
        lock.withLock { mainThread }
    }

    /// Say how many messages are encrypted.
    ///
    /// - Parameter count: The number the results carry.
    func setEncrypted(_ count: UInt32) {
        lock.withLock { encrypted = count }
    }

    /// Make the calls fail, or work again.
    ///
    /// - Parameter error: The error to throw, or `nil`.
    func setFailure(_ error: RimuError?) {
        lock.withLock { failure = error }
    }

    /// Make the next call wait.
    ///
    /// - Parameter call: What it waits for.
    func hold(_ call: HeldCall) {
        lock.withLock { held = call }
    }

    /// Note a call and answer it.
    ///
    /// - Parameter call: The call.
    /// - Returns: "message 7" or "conversation 3, 2, 1: <subject>".
    /// - Throws: The error set.
    func answer(_ call: Call) throws -> CopiedMarkdown {
        let (waits, error, unreadable): (HeldCall?, RimuError?, UInt32) = lock.withLock {
            received.append(call)
            mainThread += Thread.isMainThread ? 1 : 0
            defer { held = nil }
            return (held, failure, encrypted)
        }
        waits?.wait()
        if let error {
            throw error
        }
        switch call.scope {
        case .message(let id):
            return CopiedMarkdown(markdown: "message \(id)", messages: 1, encrypted: min(unreadable, 1))
        case .conversation(let subject):
            let ids: String = call.messages.map { "\($0.messageId)" }.joined(separator: ", ")
            return CopiedMarkdown(
                markdown: "conversation \(ids): \(subject)", messages: UInt32(call.messages.count), encrypted: unreadable)
        }
    }
}

extension FakeMailService {
    /// See `CopiedMarkdownService.copiedMarkdown(messages:scope:)`.
    ///
    /// - Parameters:
    ///   - messages: The messages of the conversation.
    ///   - scope: What is copied.
    /// - Returns: A text that names what was copied.
    /// - Throws: The error a test set.
    func copiedMarkdown(messages: [MarkdownMessage], scope: MarkdownScope) throws -> CopiedMarkdown {
        try copiedMarkdownStore.answer(FakeCopiedMarkdownStore.Call(messages: messages, scope: scope))
    }
}
