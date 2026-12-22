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
    /// Whether `text` is only what the user typed (a quick reply), so
    /// nothing has to be left out of it to find a template field.
    public let isOwnText: Bool
    /// Whether the subject is the user's own (a new message), so a
    /// template field in it counts.
    public let subjectIsOwn: Bool

    /// Create an input.
    ///
    /// - Parameters:
    ///   - subject: The subject.
    ///   - text: The text to read.
    ///   - signature: The signature, or `nil`.
    ///   - hasFile: Whether a file is attached.
    public init(
        subject: String, text: String, signature: String?, hasFile: Bool, isOwnText: Bool = false,
        subjectIsOwn: Bool = true
    ) {
        self.subject = subject
        self.text = text
        self.signature = signature
        self.hasFile = hasFile
        self.isOwnText = isOwnText
        self.subjectIsOwn = subjectIsOwn
    }

    /// Whether two inputs are the same to the check. Texts are compared
    /// by their bytes: the core may find a word in one spelling of an
    /// accented letter and not in another.
    ///
    /// - Parameters:
    ///   - one: An input.
    ///   - other: Another.
    /// - Returns: `true` when a check of one also answers for the other.
    public static func == (one: AttachmentCheckInput, other: AttachmentCheckInput) -> Bool {
        ExactText(text: one.subject) == ExactText(text: other.subject)
            && ExactText(text: one.text) == ExactText(text: other.text)
            && one.signature.map(ExactText.init) == other.signature.map(ExactText.init)
            && one.hasFile == other.hasFile && one.isOwnText == other.isOwnText && one.subjectIsOwn == other.subjectIsOwn
    }
}

/// What holds a Send back once: a template field still in the message, or
/// a word that says a file is attached while none is.
public enum SendWarningFinding: Equatable, Sendable {
    /// A template field left unfilled, as written ("{first name}").
    case field(String)
    /// The attachment word the user wrote ("attached").
    case attachment(String)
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

    /// What the last check found: an unfilled template field first, else
    /// the attachment word while the draft has no file.
    public private(set) var finding: SendWarningFinding?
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
    /// What the last refusal was about; only a press for the same is its confirmation.
    @ObservationIgnored private var refusedInput: AttachmentCheckInput?
    /// What a Send was let through with.
    private struct Clearance {
        /// What was checked.
        let input: AttachmentCheckInput
        /// Whether an attachment word counted (`readsWords(in:)`).
        let readsWords: Bool
        /// Whether the user chose to send an unfilled field in it.
        let acceptsField: Bool
    }

    /// What the Send under way was let through with: nothing was found in
    /// it, or the user chose to send it anyway.
    @ObservationIgnored private var clearance: Clearance?
    /// When the last refusal happened.
    @ObservationIgnored private var refusedAt: ContinuousClock.Instant?
    /// Bumped with every change of the draft, so an older check's answer is dropped.
    @ObservationIgnored private var generation: Int = 0

    /// Create the warning of a draft.
    public init() {}

    /// The attachment word the last check found, if that is what it found.
    public var mention: String? {
        switch finding {
        case .attachment(let word): return word
        case .field, nil: return nil
        }
    }

    /// The line to show, or `nil`: "The message still has {first name} in
    /// it." for an unfilled field (there is no setting for that), or the
    /// word found while the missing attachment setting is on.
    public var line: String? {
        switch finding {
        case .field(let field):
            return TemplateText.unfilled(field)
        case .attachment(let word):
            return isEnabled() ? AttachmentWarningText.line(word) : nil
        case nil:
            return nil
        }
    }

    /// Whether the button reads "Send Anyway": a Send was held back, for a
    /// field or with the missing attachment setting on.
    public var isRefused: Bool {
        refused && (isEnabled() || holdsField)
    }

    /// Whether what was found is an unfilled field.
    private var holdsField: Bool {
        switch finding {
        case .field: return true
        case .attachment, nil: return false
        }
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
    ///   - isOwnText: Whether the text is only what the user typed.
    ///   - subjectIsOwn: Whether the subject is the user's own (a new message).
    ///   - service: The core's check.
    ///   - input: Reads what to check when the debounce is over.
    func schedule(
        hasFile: Bool, service: AttachmentMentionService, input: @escaping @MainActor () -> AttachmentCheckInput?
    ) {
        generation += 1
        checkTask?.cancel()
        checkTask = nil
        if !isEnabled() || hasFile, !holdsField {
            // No word can count now; a field is looked for all the same.
            finding = nil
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
            let found: SendWarningFinding? = await Self.ask(
                service, input, readsWords: self.isEnabled() && !input.hasFile)
            // A newer change or a refusal came meanwhile: this answer is stale.
            guard !Task.isCancelled, current == self.generation else {
                return
            }
            self.show(found)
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
    /// What the draft holds is read again after the check: an answer about
    /// an earlier text, or made before the setting was switched, is
    /// dropped and the draft checked again (`allows` tells what was let
    /// through). A press confirms only the refusal of what
    /// the draft still holds.
    ///
    /// - Parameters:
    ///   - scheduled: The Send Later time picked, or `nil` for Send.
    ///   - input: Reads what the draft holds now.
    ///   - service: The core's check.
    /// - Returns: Whether to queue the message, and when.
    func decide(
        scheduled: Date?, input: @MainActor () -> AttachmentCheckInput, service: AttachmentMentionService
    ) async -> AttachmentSendDecision {
        var scheduled: Date? = scheduled
        clearance = nil
        if refused, !isRefused {
            // The setting was switched off after an attachment refusal.
            endRefusal()
        }
        if refused {
            if let refusedAt, now() - refusedAt < Self.confirmInterval {
                return .hold
            }
            scheduled = scheduled ?? refusedSchedule
            let refusedInput: AttachmentCheckInput? = self.refusedInput
            let current: AttachmentCheckInput = input()
            let acceptsField: Bool = holdsField
            endRefusal()
            if refusedInput == current {
                clearance = Clearance(input: current, readsWords: readsWords(in: current), acceptsField: acceptsField)
                return .send(at: scheduled)
            }
        }
        isChecking = true
        let isClear: Bool = await check(scheduled: scheduled, input: input, service: service)
        isChecking = false
        guard isClear else {
            return .hold
        }
        show(nil as SendWarningFinding?)
        return .send(at: scheduled)
    }

    /// Check a Send under way again: its text, subject or files changed
    /// after `decide` let it go. What is found holds it back as there,
    /// also after "Send Anyway": that was said of the text as it was.
    ///
    /// - Parameters:
    ///   - scheduled: The Send Later time, or `nil` for Send.
    ///   - input: Reads what the message holds now.
    ///   - service: The core's check.
    /// - Returns: Whether the message may be queued as it was read last (`allows`).
    func allowsChange(
        scheduled: Date?, input: @MainActor () -> AttachmentCheckInput, service: AttachmentMentionService
    ) async -> Bool {
        await check(scheduled: scheduled, input: input, service: service)
    }

    /// Whether the Send under way was let through with this, under the
    /// setting as it is now.
    ///
    /// - Parameter input: What the message holds.
    /// - Returns: `false` when it has to be checked (`allowsChange`).
    func allows(_ input: AttachmentCheckInput) -> Bool {
        guard let clearance, clearance.input == input else {
            return false
        }
        return clearance.readsWords || !readsWords(in: input)
    }

    /// Whether an attachment word counts: the setting is on and no file is attached.
    ///
    /// - Parameter input: What the message holds.
    /// - Returns: `false` when only an unfilled field holds a Send back.
    private func readsWords(in input: AttachmentCheckInput) -> Bool {
        isEnabled() && !input.hasFile
    }

    /// Check what the draft holds until an answer is about what it still
    /// holds, then clear that or hold the Send back for it. A field the
    /// user chose to send in the same text is not looked for again.
    ///
    /// - Parameters:
    ///   - scheduled: The Send Later time, or `nil` for Send.
    ///   - input: Reads what the draft holds now.
    ///   - service: The core's check.
    /// - Returns: `true` when nothing was found.
    private func check(
        scheduled: Date?, input: @MainActor () -> AttachmentCheckInput, service: AttachmentMentionService
    ) async -> Bool {
        while true {
            let read: AttachmentCheckInput = input()
            let readsWords: Bool = self.readsWords(in: read)
            let acceptsField: Bool = clearance.map { $0.acceptsField && $0.input == read } ?? false
            let found: SendWarningFinding? = await Self.ask(
                service, read, readsWords: readsWords, readsFields: !acceptsField)
            guard input() == read, self.readsWords(in: read) == readsWords else {
                continue
            }
            guard let found else {
                clearance = Clearance(input: read, readsWords: readsWords, acceptsField: acceptsField)
                return true
            }
            refuse(found, scheduled: scheduled)
            refusedInput = read
            return false
        }
    }

    /// Hold a Send back for a word.
    ///
    /// - Parameters:
    ///   - word: The word found.
    ///   - scheduled: The Send Later time picked, if any.
    func refuse(word: String, scheduled: Date?) {
        refuse(.attachment(word), scheduled: scheduled)
    }

    /// Hold a Send back for what was found: the line shows, the button
    /// reads "Send Anyway", the refusal is shown and read.
    ///
    /// - Parameters:
    ///   - found: The field or the word.
    ///   - scheduled: The Send Later time picked, if any.
    func refuse(_ found: SendWarningFinding, scheduled: Date?) {
        // Any check still pending is older than this answer.
        generation += 1
        checkTask?.cancel()
        finding = found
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
        show(word.map(SendWarningFinding.attachment))
    }

    /// Show a check's answer; VoiceOver reads the line when it appears or
    /// becomes another one.
    ///
    /// - Parameter found: The field or the word found, or `nil`.
    func show(_ found: SendWarningFinding?) {
        let before: String? = line
        finding = found
        if let line, line != before {
            announce(line)
        }
    }

    /// The missing attachment setting was switched off: a Send held back
    /// for an attachment word is no longer held. One held back for a field
    /// stays so, with the time chosen for it.
    func endAttachmentRefusal() {
        if !holdsField {
            endRefusal()
        }
    }

    /// End a refusal: the button reads "Send" again.
    func endRefusal() {
        refused = false
        refusedSchedule = nil
        refusedInput = nil
        refusedAt = nil
        highlightsLine = false
    }

    /// Look for what would hold a Send back, off the main thread: a
    /// template field in the user's own text, or in the subject of a new
    /// message, comes first; then the attachment word.
    ///
    /// - Parameters:
    ///   - service: The core's check.
    ///   - input: What to read.
    ///   - readsWords: Whether an attachment word counts (the setting is on and no file is attached).
    ///   - readsFields: Whether an unfilled field counts.
    /// - Returns: What was found, or `nil`.
    private static func ask(
        _ service: AttachmentMentionService, _ input: AttachmentCheckInput, readsWords: Bool, readsFields: Bool = true
    ) async -> SendWarningFinding? {
        await Background.value {
            if readsFields, input.text.contains("{") {
                let own: String =
                    input.isOwnText ? input.text : service.ownMarkdown(markdown: input.text, signature: input.signature)
                if let field = TemplateFields.firstWritten(in: own) {
                    return .field(field)
                }
            }
            if readsFields, input.subjectIsOwn, let field = TemplateFields.firstWritten(in: input.subject) {
                return .field(field)
            }
            guard readsWords else {
                return nil
            }
            return service.attachmentMention(subject: input.subject, markdown: input.text, signature: input.signature)
                .map(SendWarningFinding.attachment)
        }
    }
}
