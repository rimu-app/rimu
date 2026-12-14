import Foundation
import Observation

/// What the missing attachment check reads from a draft.
public struct AttachmentCheckInput: Equatable, Sendable {
    /// The subject.
    public let subject: String
    /// The text to read: a compose window's whole Markdown, a quick reply's
    /// own text.
    public let text: String
    /// The sending account's signature as the editor wrote it, or `nil`.
    public let signature: String?
    /// Whether the draft carries a file (`ComposeDraft.hasAttachedFile`).
    public let hasFile: Bool

    /// Create an input.
    ///
    /// - Parameters:
    ///   - subject: The subject.
    ///   - text: The text to read.
    ///   - signature: The signature, or `nil`.
    ///   - hasFile: Whether a file is attached.
    public init(subject: String, text: String, signature: String?, hasFile: Bool) {
        self.subject = subject
        self.text = text
        self.signature = signature
        self.hasFile = hasFile
    }
}

/// What a Send does after the missing attachment check.
public enum AttachmentSendDecision: Equatable, Sendable {
    /// Go on and queue the message, at this time ("Send Later"), else now.
    case send(at: Date?)
    /// Queue nothing: the warning refused it, or the press came too soon
    /// after a refusal to count as the second one.
    case hold
}

/// The missing attachment warning of one draft (Figma "36 · Missing
/// attachment warning"). While writing, about a second after the last
/// change, the core is asked off the main thread whether the text mentions
/// a file (`AttachmentMentionService`); with a word and no file the line
/// "You wrote “attached”, but no file is attached." shows. A Send with
/// the word and no file is held back once (`refused`): the button reads
/// "Send Anyway" (or "Schedule Anyway", keeping the chosen time) and the
/// next press sends. Editing the text or subject, or adding a file, ends
/// the refusal. With the setting off there is no line and no refusal.
@MainActor
@Observable
public final class AttachmentWarning {
    /// How long after the last change the check runs.
    public nonisolated static let defaultDebounce: Duration = .seconds(1)
    /// The least time between a refusal and the press that confirms it, so
    /// a key repeat or a doubled event of one press never sends.
    public nonisolated static let confirmInterval: Duration = .milliseconds(400)

    /// The word the last check found, while the draft has no file.
    public private(set) var mention: String?
    /// Whether the last Send was held back (the button reads "Send Anyway").
    public private(set) var refused: Bool = false
    /// The time a held-back "Send Later" pick chose; kept for the confirming press.
    public private(set) var refusedSchedule: Date?
    /// Whether the refusal is shown on the line itself (an amber
    /// background) instead of by motion, because Reduce Motion was on.
    public private(set) var highlightsLine: Bool = false
    /// Counts the refusals shown with motion; the compose window shakes and
    /// the quick reply glows when it changes.
    public private(set) var effects: Int = 0
    /// Whether a Send is being checked; another Send waits for nothing and
    /// does nothing meanwhile.
    @ObservationIgnored public private(set) var isChecking: Bool = false
    /// The pending check while writing; exposed so tests can await it.
    @ObservationIgnored public private(set) var checkTask: Task<Void, Never>?

    /// Whether the warning is on (Settings › General › "Warn about missing
    /// attachments"), read whenever it matters.
    @ObservationIgnored var isEnabled: @MainActor () -> Bool = { true }
    /// Whether Reduce Motion is on, read at a refusal.
    @ObservationIgnored var reducesMotion: @MainActor () -> Bool = {
        AttachmentWarningSnapshotSample.reducesMotion ?? Motion.systemReduces
    }
    /// The clock for the confirm interval.
    @ObservationIgnored var now: @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
    /// The delay between the last change and the check.
    @ObservationIgnored var debounce: Duration = AttachmentWarning.defaultDebounce
    /// Waits out the debounce; tests replace it.
    @ObservationIgnored var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Speaks a line to VoiceOver.
    @ObservationIgnored var announce: @MainActor (String) -> Void = { Announcer.say($0) }
    /// The user's own text when the draft's Markdown holds more than what
    /// was typed (a quick reply: its text without the generated tail); `nil`
    /// or a `nil` answer reads the whole Markdown.
    @ObservationIgnored var ownText: (@MainActor () -> String?)?
    /// When the last refusal happened.
    @ObservationIgnored private var refusedAt: ContinuousClock.Instant?
    /// Bumped with every change of the draft, so an older check's answer is dropped.
    @ObservationIgnored private var generation: Int = 0

    /// Create the warning of a draft.
    public init() {}

    /// The line to show, or `nil`: the word found while the setting is on.
    public var line: String? {
        guard isEnabled(), let mention else {
            return nil
        }
        return AttachmentWarningText.line(mention)
    }

    /// Whether the button reads "Send Anyway": a Send was held back and the setting is on.
    public var isRefused: Bool {
        refused && isEnabled()
    }

    /// The primary button's title: "Send", "Send Anyway" or "Schedule Anyway".
    public var sendTitle: String {
        AttachmentWarningText.sendTitle(isRefused: isRefused, schedules: refusedSchedule != nil)
    }

    /// Whether the line has its amber background: refused with Reduce Motion on.
    public var showsHighlight: Bool {
        isRefused && highlightsLine && line != nil
    }

    /// The draft changed. A change of its text, subject or files ends a
    /// refusal; a file clears the line at once; otherwise the check runs
    /// again after the debounce.
    ///
    /// - Parameters:
    ///   - hasFile: Whether the changed draft carries a file.
    ///   - service: The core's check.
    ///   - input: Reads what to check when the debounce is over.
    func draftChanged(
        hasFile: Bool, service: AttachmentMentionService, input: @escaping @MainActor () -> AttachmentCheckInput?
    ) {
        endRefusal()
        schedule(hasFile: hasFile, service: service, input: input)
    }

    /// Check again after the debounce without ending a refusal (a draft
    /// opened, the setting switched on).
    ///
    /// - Parameters:
    ///   - hasFile: Whether the draft carries a file.
    ///   - service: The core's check.
    ///   - input: Reads what to check when the debounce is over.
    func schedule(
        hasFile: Bool, service: AttachmentMentionService, input: @escaping @MainActor () -> AttachmentCheckInput?
    ) {
        generation += 1
        checkTask?.cancel()
        checkTask = nil
        guard isEnabled(), !hasFile else {
            mention = nil
            return
        }
        let current: Int = generation
        let delay: Duration = debounce
        let sleep: @Sendable (Duration) async throws -> Void = self.sleep
        checkTask = Task { @MainActor [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard let self, current == self.generation, let input = input() else {
                return
            }
            let word: String? = input.hasFile ? nil : await Self.ask(service, input)
            // A newer change or a refusal came meanwhile: this answer is stale.
            guard !Task.isCancelled, current == self.generation else {
                return
            }
            self.show(word)
        }
    }

    /// Decide a Send. With the setting off, or a file attached, it goes on.
    /// After a refusal the next press sends (at the time a held-back Send
    /// Later pick chose, unless this press chose one), unless it comes
    /// sooner than `confirmInterval`. Otherwise the core reads the current
    /// text now (not the debounced answer, so a word typed just before Send
    /// is caught) and a word holds the Send back: the line shows, the
    /// button turns to "Send Anyway", the window shakes (or, with Reduce
    /// Motion, the line gets its background) and VoiceOver reads the line.
    ///
    /// - Parameters:
    ///   - scheduled: The Send Later time picked, or `nil` for Send.
    ///   - input: What the draft holds now.
    ///   - service: The core's check.
    /// - Returns: Whether to queue the message, and when.
    func decide(
        scheduled: Date?, input: AttachmentCheckInput, service: AttachmentMentionService
    ) async -> AttachmentSendDecision {
        guard isEnabled() else {
            endRefusal()
            return .send(at: scheduled)
        }
        if refused {
            if let refusedAt, now() - refusedAt < Self.confirmInterval {
                return .hold
            }
            let time: Date? = scheduled ?? refusedSchedule
            endRefusal()
            return .send(at: time)
        }
        guard !input.hasFile else {
            return .send(at: scheduled)
        }
        isChecking = true
        let word: String? = await Self.ask(service, input)
        isChecking = false
        guard let word else {
            show(nil)
            return .send(at: scheduled)
        }
        refuse(word: word, scheduled: scheduled)
        return .hold
    }

    /// Hold a Send back for a word.
    ///
    /// - Parameters:
    ///   - word: The word found.
    ///   - scheduled: The Send Later time picked, if any.
    func refuse(word: String, scheduled: Date?) {
        // Any check still pending is older than this answer.
        generation += 1
        checkTask?.cancel()
        mention = word
        refused = true
        refusedSchedule = scheduled
        refusedAt = now()
        if reducesMotion() {
            highlightsLine = true
        } else {
            highlightsLine = false
            effects += 1
        }
        if let line {
            announce(line)
        }
    }

    /// Show a check's answer; VoiceOver reads the line when it appears.
    ///
    /// - Parameter word: The word found, or `nil`.
    func show(_ word: String?) {
        let wasShown: Bool = line != nil
        mention = word
        if !wasShown, let line {
            announce(line)
        }
    }

    /// End a refusal: the button reads "Send" again.
    func endRefusal() {
        refused = false
        refusedSchedule = nil
        refusedAt = nil
        highlightsLine = false
    }

    /// Ask the core off the main thread.
    ///
    /// - Parameters:
    ///   - service: The core's check.
    ///   - input: What to read.
    /// - Returns: The word found, or `nil`.
    private static func ask(_ service: AttachmentMentionService, _ input: AttachmentCheckInput) async -> String? {
        await Background.value {
            service.attachmentMention(subject: input.subject, markdown: input.text, signature: input.signature)
        }
    }
}
