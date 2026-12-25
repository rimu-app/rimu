import Foundation
import Observation

/// What the user answers when a draft is not saved at a quit.
enum QuitAnswer: CaseIterable, Equatable, Sendable {
    /// Quit without the draft ("Quit Anyway").
    case quitAnyway
    /// Keep the app open ("Cancel").
    case cancel
    /// Save it again, and quit if that works ("Try Again").
    case tryAgain
}

/// "“Q1 roadmap review” isn't saved": the question an ordinary quit asks
/// about a draft that could not be saved (Figma 680:98375).
struct QuitQuestion: Equatable, Identifiable, Sendable {
    /// Tells one question from the next.
    let id: UUID = UUID()
    /// The draft's subject.
    let subject: String
    /// Why it is not saved.
    let reason: String

    /// The title.
    var title: String {
        "\(UnsavedDraftText.name(subject: subject)) isn't saved"
    }
}

/// The question that is open, and the quit that waits for its answer.
@MainActor
@Observable
final class QuitQuestionModel {
    /// The open question, if any.
    private(set) var question: QuitQuestion?
    /// The quit that waits.
    @ObservationIgnored private var waiting: CheckedContinuation<QuitAnswer, Never>?

    /// Ask, and wait for the answer. A question still open is answered with Cancel.
    ///
    /// - Parameter question: The question.
    /// - Returns: The answer.
    func ask(_ question: QuitQuestion) async -> QuitAnswer {
        answer(.cancel)
        self.question = question
        return await withCheckedContinuation { waiting = $0 }
    }

    /// Answer the open question; nothing happens without one.
    ///
    /// - Parameter answer: The answer.
    func answer(_ answer: QuitAnswer) {
        question = nil
        let quit: CheckedContinuation<QuitAnswer, Never>? = waiting
        waiting = nil
        quit?.resume(returning: answer)
    }

    /// A key while the question is open: Return tries again, Esc cancels, the arrows go on.
    ///
    /// - Parameter key: The key.
    /// - Returns: Whether the key was taken.
    func handleKey(_ key: PaletteKey) -> Bool {
        switch key {
        case .run:
            answer(.tryAgain)
            return true
        case .close:
            answer(.cancel)
            return true
        case .up, .down:
            return false
        }
    }
}

/// Why a draft is not saved, for the question at a quit.
enum UnsavedReason {
    /// A save was not over in time.
    static let tooSlow: String = "Saving took too long."
    /// The disk is full.
    static let diskFull: String = "Not enough disk space."
    /// What SQLite and the system say when there is no room, inside the core's messages.
    private static let diskFullMessages: [String] = [
        "database or disk is full", "No space left on device", "Disk quota exceeded",
    ]

    /// The reason in an error's message, as a sentence.
    ///
    /// - Parameter message: The message, without what failed.
    /// - Returns: "Not enough disk space." for a full disk, else the message itself.
    static func text(_ message: String) -> String {
        if diskFullMessages.contains(where: { message.localizedCaseInsensitiveContains($0) }) {
            return diskFull
        }
        let sentence: String = message.prefix(1).uppercased() + message.dropFirst()
        return sentence.isEmpty || sentence.hasSuffix(".") ? sentence : sentence + "."
    }
}
