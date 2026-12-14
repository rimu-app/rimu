import Foundation
import RimuCore
import RimuUI

/// The missing attachment check of the in-memory `MailService`: a
/// replaceable rule (none by default, so no other test sees a warning) and
/// a record of the calls. Calls are not added to the fake's call log, so
/// tests that compare that log are not affected by the check.
final class FakeAttachmentMentionStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The rule: the word found in a subject and text, or `nil`.
    private var rule: @Sendable (_ subject: String, _ markdown: String) -> String? = { _, _ in nil }
    /// The calls so far: subject, text and signature.
    private var received: [(subject: String, markdown: String, signature: String?)] = []
    /// How many calls ran on the main thread.
    private var mainThread: Int = 0

    /// Use a rule for the next calls.
    ///
    /// - Parameter rule: The word found in a subject and text, or `nil`.
    func setRule(_ rule: @escaping @Sendable (_ subject: String, _ markdown: String) -> String?) {
        lock.withLock { self.rule = rule }
    }

    /// Find the whole word "attached" (any case) in the subject or text, as typed.
    func findAttached() {
        setRule { subject, markdown in
            Self.wholeWord("attached", in: markdown) ?? Self.wholeWord("attached", in: subject)
        }
    }

    /// The calls so far.
    var calls: [(subject: String, markdown: String, signature: String?)] {
        lock.withLock { received }
    }

    /// How many calls ran on the main thread.
    var mainThreadCalls: Int {
        lock.withLock { mainThread }
    }

    /// Answer a call with the rule.
    ///
    /// - Parameters:
    ///   - subject: The subject.
    ///   - markdown: The text.
    ///   - signature: The signature.
    /// - Returns: The word the rule found.
    func answer(subject: String, markdown: String, signature: String?) -> String? {
        // The rule runs outside the lock, so a test's rule may wait.
        let rule: @Sendable (String, String) -> String? = lock.withLock {
            if Thread.isMainThread {
                mainThread += 1
            }
            received.append((subject, markdown, signature))
            return self.rule
        }
        return rule(subject, markdown)
    }

    /// A word as written in a text, matched whole and without regard to case.
    ///
    /// - Parameters:
    ///   - word: The word.
    ///   - text: The text.
    /// - Returns: The word as the text spells it, or `nil`.
    static func wholeWord(_ word: String, in text: String) -> String? {
        let pattern: String = "\\b\(NSRegularExpression.escapedPattern(for: word))\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(match.range, in: text)
        else {
            return nil
        }
        return String(text[range])
    }
}

extension FakeMailService {
    /// See `MailService.attachmentMention(subject:markdown:signature:)`: the store's rule.
    ///
    /// - Parameters:
    ///   - subject: The subject.
    ///   - markdown: The text.
    ///   - signature: The signature.
    /// - Returns: The word found, or `nil`.
    func attachmentMention(subject: String, markdown: String, signature: String?) -> String? {
        attachmentMentions.answer(subject: subject, markdown: markdown, signature: signature)
    }
}
