import Foundation
import RimuCore
import RimuUI

/// The message source calls of the in-memory `MailService`: the raw bytes
/// and header list of a message, and messages opened from a file. Calls are
/// kept here and not in the fake's call log, so tests that compare that log
/// are not affected.
final class FakeMessageSourceStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// Raw bytes set by a test, by message id.
    private var rawByID: [UInt64: Data] = [:]
    /// Header lists set by a test, by message id.
    private var headersByID: [UInt64: [SourceHeader]] = [:]
    /// The error the raw and header calls throw, if set.
    private var failure: RimuError?
    /// The id the next opened file gets.
    private var nextFileID: UInt64 = 1 << 62
    /// The calls so far: "rawMessage 1", "messageHeaders 1", "openMessageFile".
    private var received: [String] = []
    /// How many calls ran on the main thread.
    private var mainThread: Int = 0

    /// Set a message's raw bytes.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - id: The message id.
    func setRaw(_ data: Data, for id: UInt64) {
        lock.withLock { rawByID[id] = data }
    }

    /// Set a message's header list.
    ///
    /// - Parameters:
    ///   - headers: The headers, in order.
    ///   - id: The message id.
    func setHeaders(_ headers: [SourceHeader], for id: UInt64) {
        lock.withLock { headersByID[id] = headers }
    }

    /// Make the raw and header calls fail, or work again.
    ///
    /// - Parameter error: The error to throw, or `nil`.
    func setFailure(_ error: RimuError?) {
        lock.withLock { failure = error }
    }

    /// The calls so far.
    var calls: [String] {
        lock.withLock { received }
    }

    /// How many calls ran on the main thread.
    var mainThreadCalls: Int {
        lock.withLock { mainThread }
    }

    /// Note a call, and give the error set for it.
    ///
    /// - Parameter name: The call.
    /// - Returns: The error to throw, or `nil`.
    private func note(_ name: String) -> RimuError? {
        lock.withLock {
            received.append(name)
            if Thread.isMainThread {
                mainThread += 1
            }
            return failure
        }
    }

    /// The raw bytes of a message: what a test set, else a small message
    /// made from the id.
    ///
    /// - Parameter id: The message id.
    /// - Returns: The bytes.
    /// - Throws: The failure set by `setFailure`.
    func raw(_ id: UInt64) throws -> Data {
        if let failure = note("rawMessage \(id)") {
            throw failure
        }
        return lock.withLock { rawByID[id] } ?? FakeMailService.sampleRaw(id)
    }

    /// The header list of a message: what a test set, else the headers of
    /// its raw bytes, split at the first colon (no unfolding or decoding).
    ///
    /// - Parameter id: The message id.
    /// - Returns: The headers, in order.
    /// - Throws: The failure set by `setFailure`.
    func headers(_ id: UInt64) throws -> [SourceHeader] {
        if let failure = note("messageHeaders \(id)") {
            throw failure
        }
        if let set = lock.withLock({ headersByID[id] }) {
            return set
        }
        let raw: Data = lock.withLock { rawByID[id] } ?? FakeMailService.sampleRaw(id)
        return FakeMailService.plainHeaders(of: raw)
    }

    /// Take a file's bytes as a message: they must start with a header line.
    ///
    /// - Parameter bytes: The file's bytes.
    /// - Returns: The new message's id, and its headers.
    /// - Throws: `RimuError.Invalid` for bytes with no header line.
    func open(_ bytes: Data) throws -> (id: UInt64, headers: [SourceHeader]) {
        _ = note("openMessageFile")
        let headers: [SourceHeader] = FakeMailService.plainHeaders(of: bytes)
        guard !headers.isEmpty else {
            throw RimuError.Invalid(message: "not a message")
        }
        return lock.withLock {
            let id: UInt64 = nextFileID
            nextFileID += 1
            rawByID[id] = bytes
            return (id, headers)
        }
    }
}

extension FakeMailService {
    /// The raw message the fake makes up for an id.
    ///
    /// - Parameter id: The message id.
    /// - Returns: Two headers and a body, with CRLF line ends.
    static func sampleRaw(_ id: UInt64) -> Data {
        Data("From: Sender \(id) <sender\(id)@example.com>\r\nSubject: Subject \(id)\r\n\r\nBody \(id)\r\n".utf8)
    }

    /// The header lines of raw bytes, each split at its first colon. A line
    /// with no colon ends the list, so bytes that are not a message give none.
    ///
    /// - Parameter raw: The bytes.
    /// - Returns: The headers, in order.
    static func plainHeaders(of raw: Data) -> [SourceHeader] {
        var headers: [SourceHeader] = []
        // By unicode scalar: "\r\n" is one Character, which a split of Characters at "\n" would miss.
        for line: String in String(decoding: raw, as: UTF8.self).components(separatedBy: "\n") {
            let text: String = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard let colon = text.firstIndex(of: ":"), colon != text.startIndex else {
                break
            }
            let value: String = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers.append(SourceHeader(name: String(text[..<colon]), value: value))
        }
        return headers
    }

    /// See `MessageSourceService.rawMessage(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: Its bytes.
    /// - Throws: `RimuError.NotFound` for an unknown message, or the failure a test set.
    func rawMessage(messageId: UInt64) throws -> Data {
        guard knowsMessage(messageId) else {
            throw RimuError.NotFound(message: "no message \(messageId)")
        }
        return try messageSource.raw(messageId)
    }

    /// See `MessageSourceService.messageHeaders(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: Its headers, in order.
    /// - Throws: `RimuError.NotFound` for an unknown message, or the failure a test set.
    func messageHeaders(messageId: UInt64) throws -> [SourceHeader] {
        guard knowsMessage(messageId) else {
            throw RimuError.NotFound(message: "no message \(messageId)")
        }
        return try messageSource.headers(messageId)
    }

    /// See `MessageSourceService.openMessageFile(bytes:)`.
    ///
    /// - Parameter bytes: The file's bytes.
    /// - Returns: The row of the message, which is in no mailbox.
    /// - Throws: `RimuError.Invalid` for bytes that are not a message.
    func openMessageFile(bytes: Data) throws -> MessageRow {
        let opened: (id: UInt64, headers: [SourceHeader]) = try messageSource.open(bytes)
        let subject: String = opened.headers.first { $0.name.lowercased() == "subject" }?.value ?? ""
        let row: MessageRow = MessageRow(
            id: opened.id,
            threadId: -Int64(opened.id - (1 << 62)) - 1,
            date: nil,
            subject: subject,
            fromName: "File Sender",
            fromEmail: "file@example.com",
            preview: "",
            hasAttachments: false,
            isRead: true,
            isStarred: false,
            snippet: [],
            mailboxId: nil,
            threadCount: 1,
            meaningOnly: false
        )
        addLooseMessage(row)
        return row
    }
}
