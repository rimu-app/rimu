import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A clock the tests move by hand, for the confirm interval.
@MainActor
final class AttachmentTestClock {
    /// The time it reads.
    var instant: ContinuousClock.Instant = ContinuousClock.now

    /// Move it forward.
    ///
    /// - Parameter duration: How far.
    func advance(_ duration: Duration) {
        instant = instant.advanced(by: duration)
    }
}

/// Holds every debounce until the test lets it pass.
final class AttachmentSleepGate: @unchecked Sendable {
    /// Guards the state.
    private let lock: NSLock = NSLock()
    /// Sleepers waiting.
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Whether sleeps pass at once.
    private var isOpen: Bool = false

    /// Wait until released (or at once once open).
    func sleep() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let passes: Bool = lock.withLock {
                if isOpen {
                    return true
                }
                waiting.append(continuation)
                return false
            }
            if passes {
                continuation.resume()
            }
        }
    }

    /// Let every sleeper pass, now and from now on.
    func open() {
        let sleepers: [CheckedContinuation<Void, Never>] = lock.withLock {
            isOpen = true
            defer { waiting = [] }
            return waiting
        }
        sleepers.forEach { $0.resume() }
    }
}

/// The missing attachment warning in one draft: what counts as a file,
/// the words, the debounced check and its stale answers, the refusal and
/// the press that confirms it, Reduce Motion, the setting.
@MainActor
final class AttachmentWarningTests: XCTestCase {
    /// What VoiceOver was told during the test.
    private var announced: [String] = []
    /// The announcer before the test.
    private var savedPost: (@MainActor (String) -> Void)?

    override func setUp() async throws {
        announced = []
        savedPost = Announcer.post
        Announcer.post = { [weak self] text in self?.announced.append(text) }
    }

    override func tearDown() async throws {
        if let savedPost {
            Announcer.post = savedPost
        }
    }

    /// The fake: one account, and the rule "attached" found as a whole word.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: "Gleb")
        service.attachmentMentions.findAttached()
        return service
    }

    /// A draft over the fake, its debounce held by a gate and its clock by hand.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - gate: Holds the debounce.
    ///   - clock: The clock.
    ///   - reduceMotion: Whether Reduce Motion is on.
    /// - Returns: The draft, addressed to Anna.
    private func makeDraft(
        _ service: FakeMailService, gate: AttachmentSleepGate = AttachmentSleepGate(),
        clock: AttachmentTestClock = AttachmentTestClock(), reduceMotion: Bool = false
    ) -> ComposeModel {
        let account: AccountInfo = (try? service.accounts())![0]
        let draft: ComposeModel = ComposeModel(
            draft: ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Invoice"),
            accounts: [account], initialFocus: .body, service: service, autosaveDelay: .seconds(3600))
        draft.attachmentWarning.sleep = { _ in await gate.sleep() }
        draft.attachmentWarning.now = { clock.instant }
        draft.attachmentWarning.reducesMotion = { reduceMotion }
        return draft
    }

    /// A small file.
    private let file: IncomingFile = IncomingFile(filename: "plan.pdf", mime: "application/pdf", data: Data([1, 2, 3]))

    // MARK: Rules and words

    /// Files count, images shown in the text or by a forward's original do
    /// not, an image whose reference was deleted does.
    func testWhatCountsAsAFile() {
        var draft: ComposeDraft = ComposeDraft(accountID: 1, markdown: "Hi")
        XCTAssertFalse(draft.hasAttachedFile)

        draft.attachments = [ComposeAttachment(filename: "a.pdf", mime: "application/pdf", data: Data([1]))]
        XCTAssertTrue(draft.hasAttachedFile, "a regular file")

        var forward: ComposeDraft = ComposeDraft(accountID: 1)
        forward.forwardOf = 7
        forward.attachments = [ComposeAttachment(file: DraftFile(filename: "o.pdf", mime: "application/pdf", data: Data([1]), inlineCid: nil))]
        XCTAssertTrue(forward.hasAttachedFile, "a file the forward carries")

        var inline: ComposeDraft = ComposeDraft(accountID: 1, markdown: "See ![chart](cid:img1)")
        inline.attachments = [ComposeAttachment(filename: "chart.png", mime: "image/png", data: Data([1]), inlineCid: "img1")]
        XCTAssertFalse(inline.hasAttachedFile, "an image pasted into the text")

        inline.markdown = "See the chart"
        XCTAssertTrue(inline.hasAttachedFile, "its reference deleted, it goes out as a file")

        var quoted: ComposeDraft = ComposeDraft(accountID: 1)
        quoted.quoted = QuotedOriginal(html: "<img src=\"cid:logo\">", text: "")
        quoted.attachments = [ComposeAttachment(filename: "logo.png", mime: "image/png", data: Data([1]), inlineCid: "logo")]
        XCTAssertFalse(quoted.hasAttachedFile, "an image the forwarded original shows")
    }

    /// The line and the button's titles, as drawn.
    func testWords() {
        XCTAssertEqual(AttachmentWarningText.line("attached"), "You wrote \u{201C}attached\u{201D}, but no file is attached.")
        XCTAssertEqual(AttachmentWarningText.line("Anhang"), "You wrote “Anhang”, but no file is attached.")
        XCTAssertEqual(AttachmentWarningText.sendTitle(isRefused: false, schedules: false), "Send")
        XCTAssertEqual(AttachmentWarningText.sendTitle(isRefused: false, schedules: true), "Send")
        XCTAssertEqual(AttachmentWarningText.sendTitle(isRefused: true, schedules: false), "Send Anyway")
        XCTAssertEqual(AttachmentWarningText.sendTitle(isRefused: true, schedules: true), "Schedule Anyway")
    }

    /// The bottom bar's line: errors and the attachment note come first, "Saved" last.
    func testBottomBarPriority() {
        let line: String = AttachmentWarningText.line("attached")
        XCTAssertEqual(
            ComposeBottomBar.hintText(
                sendError: "Could not send", saveError: "x", attachmentNotice: "y", attachmentWarning: line, savedText: "Saved 09:51"),
            "Could not send")
        XCTAssertEqual(
            ComposeBottomBar.hintText(
                sendError: nil, saveError: "Couldn't save", attachmentNotice: "y", attachmentWarning: line, savedText: "Saved 09:51"),
            "Couldn't save")
        XCTAssertEqual(
            ComposeBottomBar.hintText(
                sendError: nil, saveError: nil, attachmentNotice: "Over 20 MB", attachmentWarning: line, savedText: "Saved 09:51"),
            "Over 20 MB")
        XCTAssertEqual(
            ComposeBottomBar.hintText(
                sendError: nil, saveError: nil, attachmentNotice: nil, attachmentWarning: line, savedText: "Saved 09:51"),
            line)
        XCTAssertEqual(
            ComposeBottomBar.hintText(
                sendError: nil, saveError: nil, attachmentNotice: nil, attachmentWarning: nil, savedText: "Saved 09:51"),
            "Saved 09:51")
    }

    /// A held Send key's repeats are swallowed; nothing else is.
    func testRepeatedSendKey() {
        XCTAssertTrue(ComposeKey.isRepeatedSend(.send, isARepeat: true))
        XCTAssertFalse(ComposeKey.isRepeatedSend(.send, isARepeat: false))
        XCTAssertFalse(ComposeKey.isRepeatedSend(.accept, isARepeat: true))
        XCTAssertFalse(ComposeKey.isRepeatedSend(.escape, isARepeat: true))
    }

    /// Three swings each way, from and back to where the window was.
    func testShakeOffsets() {
        XCTAssertEqual(WindowShake.offsets(swings: 3, amplitude: 9), [0, -9, 9, -9, 9, -9, 9, 0])
        XCTAssertEqual(WindowShake.offsets(swings: 0, amplitude: 9), [0, 0])
        XCTAssertEqual(WindowShake.swings, 3)
        XCTAssertEqual(WindowShake.duration, 0.4, accuracy: 0.001)
        XCTAssertTrue((8...10).contains(WindowShake.amplitude))
    }

    /// The quick reply's glow: half strength at the spread, fading outward, under 1% at its reach.
    func testGlowFalloff() {
        XCTAssertEqual(QuickReplyGlow.strength(at: 3), 0.5, accuracy: 0.001)
        XCTAssertGreaterThan(QuickReplyGlow.strength(at: 0), QuickReplyGlow.strength(at: 10))
        XCTAssertLessThan(QuickReplyGlow.strength(at: QuickReplyOutline.glowReach), 0.01)
    }

    // MARK: While writing

    /// After the debounce the core reads the text off the main thread; the
    /// line shows and is spoken once; a file hides it at once.
    func testTheLineAppearsAfterTheDebounceAndAFileHidesIt() async throws {
        let service: FakeMailService = makeService()
        let gate: AttachmentSleepGate = AttachmentSleepGate()
        let draft: ComposeModel = makeDraft(service, gate: gate)

        draft.setMarkdown("The plan is attached.\n\n-- \nGleb")
        XCTAssertNil(draft.attachmentWarning.line, "nothing before the debounce")
        XCTAssertTrue(service.attachmentMentions.calls.isEmpty, "no call per keystroke")
        gate.open()
        await draft.attachmentWarning.checkTask?.value

        XCTAssertEqual(draft.attachmentWarning.line, "You wrote “attached”, but no file is attached.")
        XCTAssertEqual(service.attachmentMentions.calls.count, 1)
        XCTAssertEqual(service.attachmentMentions.calls.first?.subject, "Invoice")
        XCTAssertEqual(service.attachmentMentions.calls.first?.signature, "Gleb", "the account's signature is named")
        XCTAssertEqual(service.attachmentMentions.mainThreadCalls, 0)
        XCTAssertEqual(announced, ["You wrote “attached”, but no file is attached."])
        XCTAssertEqual(draft.attachmentWarning.sendTitle, "Send", "Send looks normal meanwhile")

        draft.setMarkdown("The plan is attached. And more.\n\n-- \nGleb")
        await draft.attachmentWarning.checkTask?.value
        XCTAssertEqual(announced.count, 1, "the line already showed: not spoken again")

        draft.attach([file])
        XCTAssertNil(draft.attachmentWarning.line, "a file hides the line at once")

        draft.removeAttachment(draft.draft.attachments[0].id)
        await draft.attachmentWarning.checkTask?.value
        XCTAssertNotNil(draft.attachmentWarning.line, "back once the file is gone")

        draft.setMarkdown("The plan follows.")
        XCTAssertNotNil(draft.attachmentWarning.line, "stays until the next check")
        await draft.attachmentWarning.checkTask?.value
        XCTAssertNil(draft.attachmentWarning.line, "the word removed")
    }

    /// An answer for text that changed while the core read it is dropped.
    func testAStaleAnswerIsDropped() async throws {
        let service: FakeMailService = makeService()
        let release: DispatchSemaphore = DispatchSemaphore(value: 0)
        let first: NSLock = NSLock()
        nonisolated(unsafe) var isFirst: Bool = true
        service.attachmentMentions.setRule { _, markdown in
            let wait: Bool = first.withLock {
                defer { isFirst = false }
                return isFirst
            }
            if wait {
                release.wait()
            }
            return FakeAttachmentMentionStore.wholeWord("attached", in: markdown)
        }
        let gate: AttachmentSleepGate = AttachmentSleepGate()
        gate.open()
        let draft: ComposeModel = makeDraft(service, gate: gate)

        draft.setMarkdown("It is attached.")
        let stale: Task<Void, Never>? = draft.attachmentWarning.checkTask
        try await QuickReplyFixtures.waitUntil { service.attachmentMentions.calls.count == 1 }
        draft.setMarkdown("Nothing here.")
        let fresh: Task<Void, Never>? = draft.attachmentWarning.checkTask
        await fresh?.value
        release.signal()
        await stale?.value

        XCTAssertNil(draft.attachmentWarning.line, "the answer about the old text is dropped")
        XCTAssertTrue(announced.isEmpty)
    }

    /// With the setting off there is no line, no check and no refusal.
    func testTheSettingOff() async throws {
        let service: FakeMailService = makeService()
        let gate: AttachmentSleepGate = AttachmentSleepGate()
        gate.open()
        let draft: ComposeModel = makeDraft(service, gate: gate)
        var on: Bool = true
        draft.attachmentWarning.isEnabled = { on }

        draft.setMarkdown("It is attached.")
        await draft.attachmentWarning.checkTask?.value
        XCTAssertNotNil(draft.attachmentWarning.line)

        on = false
        XCTAssertNil(draft.attachmentWarning.line, "the line goes at once")
        draft.setMarkdown("It is attached, really.")
        await draft.attachmentWarning.checkTask?.value
        XCTAssertNil(draft.attachmentWarning.line)
        XCTAssertEqual(service.attachmentMentions.calls.count, 1, "no check while off")

        let sent: Int64? = await draft.send()
        XCTAssertNotNil(sent, "sent at once")
    }

    // MARK: Send

    /// Send with the word and no file is held back once; the next press sends.
    func testSendIsRefusedOnceThenSends() async throws {
        let service: FakeMailService = makeService()
        let clock: AttachmentTestClock = AttachmentTestClock()
        let draft: ComposeModel = makeDraft(service, clock: clock)
        draft.setMarkdown("The plan is attached.")

        let first: Int64? = await draft.send()

        XCTAssertNil(first)
        XCTAssertEqual(draft.phase, .editing)
        XCTAssertTrue(service.sentDrafts.isEmpty, "nothing queued")
        XCTAssertTrue(draft.attachmentWarning.isRefused)
        XCTAssertEqual(draft.attachmentWarning.sendTitle, "Send Anyway")
        XCTAssertEqual(draft.attachmentWarning.effects, 1, "the window shakes")
        XCTAssertFalse(draft.attachmentWarning.showsHighlight)
        XCTAssertEqual(announced, ["You wrote “attached”, but no file is attached."], "spoken at the refusal")

        clock.advance(.milliseconds(500))
        let second: Int64? = await draft.send()

        XCTAssertNotNil(second)
        XCTAssertEqual(service.sentDrafts.count, 1)
        XCTAssertEqual(service.attachmentMentions.calls.count, 1, "the confirming press does not ask again")
    }

    /// A word typed and sent within the debounce is still caught.
    func testAWordTypedJustBeforeSendIsCaught() async {
        let service: FakeMailService = makeService()
        let draft: ComposeModel = makeDraft(service)
        draft.setMarkdown("Report attached")
        XCTAssertNil(draft.attachmentWarning.line, "the debounce has not run")

        let sent: Int64? = await draft.send()

        XCTAssertNil(sent)
        XCTAssertEqual(draft.attachmentWarning.line, "You wrote “attached”, but no file is attached.")
        XCTAssertTrue(service.sentDrafts.isEmpty)
    }

    /// A second event sooner than the confirm interval (a doubled event of
    /// one press) does not send; a later press does.
    func testATooFastSecondPressDoesNotSend() async {
        let service: FakeMailService = makeService()
        let clock: AttachmentTestClock = AttachmentTestClock()
        let draft: ComposeModel = makeDraft(service, clock: clock)
        draft.setMarkdown("Attached.")
        _ = await draft.send()

        clock.advance(.milliseconds(100))
        let tooSoon: Int64? = await draft.send()
        XCTAssertNil(tooSoon)
        XCTAssertTrue(draft.attachmentWarning.isRefused, "still Send Anyway")
        XCTAssertEqual(draft.attachmentWarning.effects, 1, "no second shake")
        XCTAssertTrue(service.sentDrafts.isEmpty)

        clock.advance(.milliseconds(400))
        let later: Int64? = await draft.send()
        XCTAssertNotNil(later)
    }

    /// Two Sends started together (one key press delivered twice) queue at most one message.
    func testTwoSendsAtOnceQueueOnce() async {
        let service: FakeMailService = makeService()
        let draft: ComposeModel = makeDraft(service)
        draft.setMarkdown("Nothing to see.")

        async let a: Int64? = draft.send()
        async let b: Int64? = draft.send()
        let results: [Int64?] = await [a, b]

        XCTAssertEqual(results.compactMap { $0 }.count, 1)
        XCTAssertEqual(service.sentDrafts.count, 1)
    }

    /// Two Sends started together with the word: one check, one refusal, nothing queued.
    func testTwoSendsAtOnceWithTheWordRefuseOnce() async {
        let service: FakeMailService = makeService()
        let draft: ComposeModel = makeDraft(service)
        draft.setMarkdown("It is attached.")

        async let a: Int64? = draft.send()
        async let b: Int64? = draft.send()
        let results: [Int64?] = await [a, b]

        XCTAssertEqual(results.compactMap { $0 }.count, 0)
        XCTAssertTrue(service.sentDrafts.isEmpty)
        XCTAssertEqual(draft.attachmentWarning.effects, 1)
        XCTAssertEqual(service.attachmentMentions.calls.count, 1)
    }

    /// Editing the text or subject, or adding a file, ends the refusal; recipients do not.
    func testEditingEndsTheRefusal() async {
        let service: FakeMailService = makeService()
        let draft: ComposeModel = makeDraft(service)
        draft.setMarkdown("Attached.")
        _ = await draft.send()
        XCTAssertTrue(draft.attachmentWarning.isRefused)

        draft.setAddresses(.cc, "mira@example.com")
        XCTAssertTrue(draft.attachmentWarning.isRefused, "a recipient is not an edit of the text")

        draft.setMarkdown("Attached!")
        XCTAssertFalse(draft.attachmentWarning.isRefused)
        XCTAssertEqual(draft.attachmentWarning.sendTitle, "Send")

        _ = await draft.send()
        XCTAssertTrue(draft.attachmentWarning.isRefused)
        draft.setSubject("Invoice, again")
        XCTAssertFalse(draft.attachmentWarning.isRefused, "the subject")

        _ = await draft.send()
        XCTAssertTrue(draft.attachmentWarning.isRefused)
        draft.attach([file])
        XCTAssertFalse(draft.attachmentWarning.isRefused, "a file")
        XCTAssertNil(draft.attachmentWarning.line)
        let sent: Int64? = await draft.send()
        XCTAssertNotNil(sent, "with a file it sends at once")
    }

    /// A Send Later pick is held back too; the button reads "Schedule
    /// Anyway" and the next press schedules it for the time picked.
    func testSendLaterKeepsItsTime() async {
        let service: FakeMailService = makeService()
        let clock: AttachmentTestClock = AttachmentTestClock()
        let draft: ComposeModel = makeDraft(service, clock: clock)
        draft.setMarkdown("Attached.")
        let time: Date = Date(timeIntervalSince1970: 1_900_000_000)

        let first: Int64? = await draft.send(at: time)

        XCTAssertNil(first)
        XCTAssertEqual(draft.attachmentWarning.sendTitle, "Schedule Anyway")
        XCTAssertEqual(draft.attachmentWarning.refusedSchedule, time)
        XCTAssertTrue(service.scheduledTimes.isEmpty)

        clock.advance(.seconds(1))
        let second: Int64? = await draft.send()

        XCTAssertNotNil(second)
        XCTAssertEqual(service.scheduledTimes, [1_900_000_000], "scheduled for the time first picked")
        XCTAssertEqual(draft.sentScheduledFor, time)
        XCTAssertTrue(service.sentDrafts.isEmpty, "not an ordinary send")
    }

    /// With Reduce Motion the refusal gives the line its background and moves nothing.
    func testReduceMotionHighlightsTheLine() async {
        let service: FakeMailService = makeService()
        let draft: ComposeModel = makeDraft(service, reduceMotion: true)
        draft.setMarkdown("Attached.")

        _ = await draft.send()

        XCTAssertTrue(draft.attachmentWarning.isRefused)
        XCTAssertTrue(draft.attachmentWarning.showsHighlight)
        XCTAssertEqual(draft.attachmentWarning.effects, 0, "no shake, no glow")
        XCTAssertEqual(announced, ["You wrote “Attached”, but no file is attached."], "the word as written")

        draft.setMarkdown("Attached?")
        XCTAssertFalse(draft.attachmentWarning.showsHighlight, "an edit ends it")
    }

    // MARK: Settings

    /// The switch is on by default and is kept.
    func testTheSettingDefaultsOnAndIsKept() {
        let store: MemoryPreferences = MemoryPreferences()
        let settings: GeneralSettings = GeneralSettings(store: store)
        XCTAssertTrue(settings.warnsAboutMissingAttachments)
        settings.warnsAboutMissingAttachments = false
        XCTAssertEqual(store.object(forKey: "general.warnsAboutMissingAttachments") as? Bool, false)
        XCTAssertFalse(GeneralSettings(store: store).warnsAboutMissingAttachments)
    }
}
