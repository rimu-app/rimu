import RimuCore
import XCTest

@testable import RimuUI

/// What a quick reply does belongs to the box, the conversation and the
/// envelope the user saw: a Send keeps its sender and recipients, a click
/// stays with its conversation when another tab comes forward, nothing
/// that runs after Esc changes the closed draft, and a restored draft is
/// the newest one with the user's own files (the reviews of the
/// twenty-third and twenty-fourth replies in docs/outgoing-signing-review.md).
@MainActor
final class QuickReplyPressTests: XCTestCase {
    /// A fake with the fixture's conversation (thread 100, open) and a
    /// second one (thread 200, message 4), and a model over it.
    ///
    /// - Parameter autosaveDelay: The delay before an edit is saved.
    /// - Returns: The fake and the model.
    private func makeModel(autosaveDelay: Duration = .seconds(3600)) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.addAccount(id: 2, email: "other@example.com", signature: "")
        service.addMessages([4], to: 10, read: true)
        service.setThread([4], threadId: 200)
        return (service, await QuickReplyFixtures.makeModel(service, autosaveDelay: autosaveDelay))
    }

    /// Wait until every task started so far has had its turn.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(150))
    }

    // MARK: Send

    /// The sender or a recipient is changed while the attachment check
    /// of a Send runs, or while the send waits for a first save: that
    /// send stops, and the next press sends what the box shows. A mode
    /// change is refused, and finishing a typed address changes nothing.
    func testAChangeOfSenderOrRecipientsStopsTheSendUnderWay() async throws {
        for waiting in ["attachment check", "first save"] {
            for change in ["nothing", "mode", "from", "cc", "removed", "finished typing"] {
                let name: String = "\(change) during \(waiting)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                await model.openQuickReply(.reply, to: 3)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                let compose: ComposeModel = quick.compose
                quick.setUserText("Original reply")
                compose.setAddresses(.to, "sender3@example.com, anna@example.com")
                var saving: Task<Void, Never>?
                if waiting == "first save" {
                    service.saveReturnDelay = 0.3
                    saving = Task { @MainActor in await compose.saveNow() }
                    try await QuickReplyFixtures.waitUntil { service.savedDraftCount == 1 }
                } else {
                    service.attachmentMentions.setRule { _, _ in
                        Thread.sleep(forTimeInterval: 0.3)
                        return nil
                    }
                }
                let sending: Task<Void, Never> = Task { @MainActor in await model.sendQuickReply() }
                try await QuickReplyFixtures.waitUntil { compose.attachmentWarning.isChecking || compose.phase == .sending }
                if waiting == "first save" {
                    try await QuickReplyFixtures.waitUntil { compose.phase == .sending }
                }

                var stops: Bool = true
                var expected: [String] = ["sender3@example.com", "anna@example.com"]
                var account: Int64 = 1
                switch change {
                case "mode":
                    await model.setQuickReplyMode(.replyAll, of: quick.press)
                    stops = false
                case "from":
                    quick.chooseFrom(accountID: 2, email: "other@example.com")
                    account = 2
                case "cc":
                    compose.setAddresses(.cc, "team@example.com, ")
                    expected.append("team@example.com")
                case "removed":
                    compose.removeChip(at: 0, in: .to)
                    expected.removeFirst()
                case "finished typing":
                    compose.finishTyping(in: .to)
                    XCTAssertEqual(compose.draft.to, "sender3@example.com, anna@example.com, ", name)
                    stops = false
                default:
                    stops = false
                }
                await saving?.value
                await sending.value
                service.saveReturnDelay = 0
                service.attachmentMentions.setRule { _, _ in nil }

                if stops {
                    XCTAssertEqual(try service.outbox(accountId: 1).count + service.outbox(accountId: 2).count, 0, name)
                    XCTAssertEqual(compose.phase, .editing, name)
                    XCTAssertTrue(quick.isOpen, name)
                    XCTAssertNil(compose.sendError, name)
                    await model.sendQuickReply()
                }
                XCTAssertEqual(try service.outbox(accountId: 3 - account).count, 0, name)
                let queued: [OutboxEntry] = try service.outbox(accountId: account)
                XCTAssertEqual(queued.count, 1, name)
                XCTAssertEqual(queued.first?.recipients.sorted(), expected.sorted(), name)
            }
        }
    }

    /// Every message in the fake's Outbox, of both accounts.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The rows.
    private func queued(_ service: FakeMailService) throws -> [OutboxEntry] {
        try service.outbox(accountId: 1) + service.outbox(accountId: 2)
    }

    /// The sender or a copy is changed while a send waits for the first
    /// save, and put back while it would prepare an image: the send
    /// stopped at the first wait. Changed and put back while the image
    /// is prepared, only what Send was pressed for is queued, with the
    /// text as it is at the end.
    func testNoIntermediateSenderOrCopyIsQueued() async throws {
        for change in ["from", "cc"] {
            for wait in ["first save", "image"] {
                let name: String = "\(change) during \(wait)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                model.openCompose(
                    ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Photo", markdown: "Here it is"), focus: .body)
                let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
                compose.attach([IncomingFile(filename: "photo.png", mime: "image/png", data: Data([1, 2, 3]))])
                compose.imageReductionOffers[compose.draft.attachments[0].id] = true
                compose.draft.attachments[0].reducesFileSize = true
                let photo: ComposeAttachment = compose.draft.attachments[0]
                let key: ImageReductionKey = ImageReductionKey(
                    attachment: photo.id, limit: compose.imageReductionLimit(for: photo))
                await compose.imageReductionsSettled()
                compose.imageReductions[key] = nil
                var released: Bool = false
                compose.imageReductionTasks[key] = Task { @MainActor in
                    while !released {
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    return .noSaving
                }
                func alter(_ altered: Bool) {
                    if change == "from" {
                        compose.chooseFrom(
                            accountID: altered ? 2 : 1, email: altered ? "other@example.com" : "me@example.com")
                    } else {
                        compose.setAddresses(.cc, altered ? "team@example.com" : "")
                    }
                }
                alter(false)

                service.saveReturnDelay = wait == "first save" ? 0.3 : 0
                let saving: Task<Void, Never> = Task { @MainActor in await compose.saveNow() }
                try await QuickReplyFixtures.waitUntil { service.savedDraftCount == 1 }
                if wait == "image" {
                    await saving.value
                }
                let sending: Task<Int64?, Never> = Task { @MainActor in await compose.send() }
                try await QuickReplyFixtures.waitUntil { compose.phase == .sending }
                if wait == "image" {
                    try await settle()
                }
                alter(true)
                await saving.value
                try await settle()
                alter(false)
                compose.setMarkdown("Here it is, at last")
                released = true
                let sent: Int64? = await sending.value

                if wait == "first save" {
                    XCTAssertNil(sent, name)
                    XCTAssertEqual(try queued(service).count, 0, name)
                    XCTAssertEqual(compose.phase, .editing, name)
                } else {
                    XCTAssertNotNil(sent, name)
                    XCTAssertEqual(try queued(service).map(\.recipients), [["anna@example.com"]], name)
                    XCTAssertEqual(try queued(service).map(\.accountId), [1], name)
                    XCTAssertEqual(service.sentDrafts.last?.markdown, "Here it is, at last", name)
                }
            }
        }
    }

    /// Send is pressed (its key in the box and in a compose window, or a
    /// Send Later time) and the sender or a copy is changed before the
    /// task runs: nothing is queued, and the next press sends what shows.
    func testAChangeRightAfterThePressStopsTheSend() async throws {
        for path in ["box key", "window key", "send later"] {
            for change in ["from", "cc"] {
                let name: String = "\(path), \(change)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                let compose: ComposeModel
                if path == "box key" {
                    await model.openQuickReply(.reply, to: 3)
                    let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                    quick.setUserText("Original reply")
                    compose = quick.compose
                } else {
                    model.openCompose(
                        ComposeDraft(accountID: 1, to: "sender3@example.com", subject: "Hi", markdown: "Hello"), focus: .body)
                    compose = try XCTUnwrap(model.compose.models.values.first)
                }
                func press() {
                    switch path {
                    case "box key":
                        XCTAssertTrue(model.handleQuickReplyKey(.compose(.send)), name)
                    case "window key":
                        XCTAssertEqual(compose.handle(.send), .handled, name)
                    default:
                        compose.startSend(at: Date(timeIntervalSinceNow: 3600))
                    }
                }
                press()
                if change == "from" {
                    compose.chooseFrom(accountID: 2, email: "other@example.com")
                } else {
                    compose.setAddresses(.cc, "team@example.com")
                }
                try await settle()
                XCTAssertEqual(try queued(service).count, 0, name)
                XCTAssertEqual(compose.phase, .editing, name)

                press()
                try await QuickReplyFixtures.waitUntil { ((try? self.queued(service)) ?? []).count == 1 }
                XCTAssertEqual(try queued(service).first?.accountId, change == "from" ? 2 : 1, name)
                XCTAssertEqual(service.lastQueuedDraft?.cc, change == "cc" ? ["team@example.com"] : [], name)
            }
        }
    }

    /// A copy is added while Send waits for a first save, and Send stops:
    /// the draft is saved with the copy by itself, in a quick reply and
    /// in a compose window.
    func testAStoppedSendSavesTheEditMadeMeanwhile() async throws {
        for inBox in [true, false] {
            let (service, model): (FakeMailService, AppModel) = await makeModel(autosaveDelay: .milliseconds(200))
            let compose: ComposeModel
            if inBox {
                await model.openQuickReply(.reply, to: 3)
                compose = try XCTUnwrap(model.reader.quickReply).compose
            } else {
                model.openCompose(ComposeDraft(accountID: 1, to: "sender3@example.com", subject: "Hi", markdown: ""), focus: .body)
                compose = try XCTUnwrap(model.compose.models.values.first)
            }
            compose.setMarkdown("Original text")
            service.saveReturnDelay = 0.3
            let saving: Task<Void, Never> = Task { @MainActor in await compose.saveNow() }
            try await QuickReplyFixtures.waitUntil { service.savedDraftCount == 1 }
            let sending: Task<Int64?, Never> = Task { @MainActor in await compose.send() }
            try await QuickReplyFixtures.waitUntil { compose.phase == .sending }
            compose.setAddresses(.cc, "team@example.com")
            await saving.value
            let sent: Int64? = await sending.value
            service.saveReturnDelay = 0
            XCTAssertNil(sent)
            let draftID: Int64 = try XCTUnwrap(compose.savedDraftID)
            try await QuickReplyFixtures.waitUntil { service.savedDraft(draftID)?.cc == ["team@example.com"] }
            try await QuickReplyFixtures.waitUntil { !compose.hasUnsavedEdit }
            XCTAssertEqual(service.savedDraftCount, 1)
            XCTAssertEqual(try queued(service).count, 0)
        }
    }

    // MARK: The conversation of a click

    /// The idle row's Reply, Reply all and Forward are clicked under one
    /// conversation and another tab comes forward before the task runs:
    /// the reply opens under its own conversation, not the other tab's.
    func testAnIdleRowClickStaysWithItsConversationWhenATabComesForward() async throws {
        for command in [MailCommand.reply, .replyAll, .forward] {
            for hasBox in [false, true] {
                let name: String = "\(command), box in the other tab: \(hasBox)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                await model.openInNewTab(4)
                let tab: MailTab = try XCTUnwrap(model.tabs.active)
                var other: QuickReplyModel?
                if hasBox {
                    await model.openQuickReply(.reply)
                    other = try XCTUnwrap(tab.reader.quickReply)
                    other?.setUserText("Unfinished notes")
                }
                model.tabs.selectMailbox()

                model.start(command, in: model.reader)
                model.tabs.activate(tab)
                try await QuickReplyFixtures.waitUntil { model.reader.quickReply != nil }
                try await settle()

                XCTAssertTrue(tab.reader.quickReply === other, name)
                XCTAssertEqual(other?.mode, hasBox ? .reply : nil, name)
                XCTAssertEqual(other?.compose.draft.info().to, hasBox ? ["sender4@example.com"] : nil, name)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                XCTAssertEqual(quick.threadID, 100, name)
                XCTAssertEqual(quick.mode, command == .reply ? .reply : command == .replyAll ? .replyAll : .forward, name)
                XCTAssertEqual(try service.outbox(accountId: 1).count, 0, name)
            }
        }
    }

    /// The idle field opens a saved forward as a forward, through the
    /// same path as a click.
    func testTheIdleFieldReopensADraftInItsOwnMode() async throws {
        let (_, model): (FakeMailService, AppModel) = await makeModel()
        await model.openQuickReply(.forward, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("See below")
        await quick.compose.saveNow()
        await model.refreshDrafts()
        model.reader.quickReply = nil

        model.start(.reply, in: model.reader)
        try await QuickReplyFixtures.waitUntil { model.reader.quickReply?.isOpen == true }
        XCTAssertEqual(model.reader.quickReply?.mode, .forward)
        XCTAssertEqual(model.reader.quickReply?.userText, "See below")
    }

    /// Reply, Reply all or Forward is asked for on one message, and
    /// another one is focused, or another tab comes forward, before the
    /// task runs: it answers the message it was asked for on, with a
    /// conversation open, with only a list row selected, and from a
    /// row's menu.
    func testAReplyAnswersTheMessageSelectedAtTheClick() async throws {
        for command in [MailCommand.reply, .replyAll, .forward] {
            for selected in ["focused message", "list row", "row menu"] {
                let name: String = "\(command) on \(selected)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                await model.openInNewTab(4)
                let tab: MailTab = try XCTUnwrap(model.tabs.active)
                model.tabs.selectMailbox()
                var target: UInt64 = 1
                switch selected {
                case "focused message":
                    _ = await model.reader.focus(end: .first)
                    target = try XCTUnwrap(model.reader.replyTargetID)
                    model.start(command, in: model.reader)
                    _ = await model.reader.focus(end: .last)
                    XCTAssertNotEqual(model.reader.replyTargetID, target, name)
                case "list row":
                    model.reader.clear()
                    XCTAssertEqual(model.actionRow?.id, 1, name)
                    model.start(command)
                    model.tabs.activate(tab)
                default:
                    model.openRowMenu(.conversation(1), at: .zero)
                    target = try XCTUnwrap(model.reader.replyTargetID)
                    let item: RowMenuItem = command == .reply ? .reply : command == .replyAll ? .replyAll : .forward
                    Task { await model.chooseRowMenu(item) }
                    model.tabs.activate(tab)
                }
                try await settle()

                XCTAssertNil(tab.reader.quickReply, name)
                let compose: ComposeModel
                if selected == "list row" {
                    XCTAssertEqual(model.compose.models.count, 1, name)
                    compose = try XCTUnwrap(model.compose.models.values.first, name)
                } else {
                    let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                    XCTAssertEqual(quick.targetID, target, name)
                    compose = quick.compose
                }
                if command == .forward {
                    XCTAssertEqual(compose.draft.forwardOf, target, name)
                    XCTAssertEqual(compose.draft.quoted?.html.contains("Body \(target)"), true, name)
                } else {
                    XCTAssertEqual(compose.draft.inReplyTo, target, name)
                    XCTAssertEqual(compose.draft.info().to, ["sender\(target)@example.com"], name)
                    XCTAssertTrue(compose.draft.markdown.contains("> quoted \(target)"), name)
                }
                XCTAssertEqual(try queued(service).count, 0, name)
            }
        }
    }

    /// The idle field shows one saved reply when it is clicked, and a
    /// newer one is saved before the task runs: the one clicked opens.
    /// When it was deleted meanwhile, nothing opens, also when the list
    /// of drafts still had it until it was read.
    func testTheIdleFieldOpensTheSavedReplyItShowed() async throws {
        for (deleted, listed) in [(false, true), (true, false), (true, true)] {
            let (service, model): (FakeMailService, AppModel) = await makeModel()
            let shown: Int64 = try service.saveDraft(
                draftId: nil,
                draft: ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Re: 1", markdown: "Shown", inReplyTo: 3).info())
            await model.refreshDrafts()
            let place: QuickReplyPlace = try XCTUnwrap(model.quickReplyPlace(in: model.reader))
            _ = try service.saveDraft(
                draftId: nil,
                draft: ComposeDraft(accountID: 1, to: "ben@example.com", subject: "Re: 1", markdown: "Newer", inReplyTo: 2).info())
            if listed {
                await model.refreshDrafts()
            }
            if deleted {
                _ = try service.deleteDraft(draftId: shown)
            }
            if !listed {
                await model.refreshDrafts()
            }
            await model.openQuickReply(nil, in: place)
            XCTAssertEqual(model.reader.quickReply?.compose.savedDraftID, deleted ? nil : shown)
            XCTAssertEqual(model.reader.quickReply == nil, deleted)
        }
    }

    /// Reply is clicked on a message while a reply is being written, and
    /// ⌘O moves that one into a window before the task runs: no second
    /// reply is started, and one draft is saved.
    func testALateReplyStartsNothingAfterTheBoxMovedToAWindow() async throws {
        let (service, model): (FakeMailService, AppModel) = await makeModel()
        await model.openQuickReply(.reply, to: 3)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("First reply")
        XCTAssertNil(quick.compose.savedDraftID)
        let place: QuickReplyPlace? = model.quickReplyPlace(in: model.reader)
        let press: QuickReplyPress = quick.press
        let replying: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(.reply, to: 3, in: place) }
        let choosing: Task<Void, Never> = Task { @MainActor in await model.chooseQuickReplyMode(.replyAll, of: press) }
        XCTAssertTrue(model.handleQuickReplyKey(.fullEditor))
        await replying.value
        await choosing.value

        XCTAssertNil(model.reader.quickReply)
        XCTAssertTrue(model.compose.model(for: quick.compose.id) === quick.compose)
        XCTAssertEqual(quick.compose.draft.info().cc, [])
        await quick.compose.saveNow()
        XCTAssertEqual(service.savedDraftCount, 1)
    }

    // MARK: Esc

    /// A control of the box is used and Esc closes the box before its
    /// task runs, with or without the box being opened again: the draft
    /// keeps its recipients and stays saved, and nothing is sent.
    func testAnActionThatStartsAfterEscDoesNothing() async throws {
        for action in ["mode", "highlighted mode", "latest", "trash", "send", "message reply"] {
            for reopens in [false, true] {
                let name: String = "\(action), opened again: \(reopens)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                await model.openQuickReply(.reply, to: 2)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                quick.setUserText("For one only")
                await quick.compose.saveNow()
                let draftID: Int64 = try XCTUnwrap(quick.compose.savedDraftID)
                await model.refreshDrafts()

                let press: QuickReplyPress = quick.press
                let place: QuickReplyPlace? = model.quickReplyPlace(in: model.reader)
                let acting: Task<Void, Never> = Task { @MainActor in
                    switch action {
                    case "mode":
                        await model.chooseQuickReplyMode(.replyAll, of: press)
                    case "highlighted mode":
                        await model.chooseQuickReplyMode(.forward, of: press)
                    case "latest":
                        await model.replyToLatestInstead(of: press)
                    case "trash":
                        await model.discardQuickReply(press)
                    case "send":
                        await model.sendQuickReply(press)
                    default:
                        await model.openQuickReply(.reply, to: 3, in: place)
                    }
                }
                XCTAssertTrue(model.handleQuickReplyKey(.compose(.escape)), name)
                if reopens {
                    quick.open()
                }
                await acting.value
                await quick.compose.saveNow()

                XCTAssertEqual(quick.isOpen, reopens, name)
                XCTAssertEqual(quick.mode, .reply, name)
                XCTAssertEqual(quick.targetID, 2, name)
                XCTAssertFalse(quick.compose.isDiscarded, name)
                XCTAssertEqual(service.savedDraft(draftID)?.to, ["sender2@example.com"], name)
                XCTAssertEqual(service.savedDraft(draftID)?.cc, [], name)
                XCTAssertEqual(try service.outbox(accountId: 1).count, 0, name)
            }
        }
    }

    // MARK: Restoring

    /// While a saved reply is read for the idle row a newer one is saved
    /// in the conversation, and the view restarts the restoring for it.
    /// Whichever read ends first, the idle row and Reply get the newer
    /// one, and both drafts stay.
    func testAnOvertakenRestoreDoesNotInstallTheOlderReply() async throws {
        for olderEndsFirst in [true, false] {
            for cancels in [true, false] {
                let name: String = "older ends first: \(olderEndsFirst), cancelled: \(cancels)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                let older: Int64 = try service.saveDraft(
                    draftId: nil,
                    draft: ComposeDraft(
                        accountID: 1, to: "anna@example.com", subject: "Re: 1", markdown: "Older", inReplyTo: 3).info())
                await model.refreshDrafts()
                service.loadDelay = olderEndsFirst ? 0.2 : 0.4
                let first: Task<Void, Never> = Task { @MainActor in await model.loadSavedQuickReply(in: model.reader) }
                try await Task.sleep(for: .milliseconds(80))
                let newer: Int64 = try service.saveDraft(
                    draftId: nil,
                    draft: ComposeDraft(
                        accountID: 1, to: "ben@example.com", subject: "Re: 1", markdown: "Newer", inReplyTo: 2).info())
                await model.refreshDrafts()
                if cancels {
                    first.cancel()
                }
                service.loadDelay = olderEndsFirst ? 0.3 : 0
                let second: Task<Void, Never> = Task { @MainActor in await model.loadSavedQuickReply(in: model.reader) }
                await first.value
                await second.value
                service.loadDelay = 0

                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                XCTAssertFalse(quick.isOpen, name)
                XCTAssertEqual(quick.compose.savedDraftID, newer, name)
                await model.openQuickReply(nil)
                XCTAssertTrue(model.reader.quickReply === quick, name)
                XCTAssertEqual(quick.compose.draft.info().to, ["ben@example.com"], name)
                XCTAssertEqual(service.savedDraft(older)?.to, ["anna@example.com"], name)
                XCTAssertNotNil(service.savedDraft(newer), name)
            }
        }
    }

    /// The files of a restored draft: the user's own stay when the mode
    /// changes, with their name and bytes, and only those that came with
    /// a forwarded original go. A file the user added that is the same
    /// as one of the original's stays once.
    func testARestoredDraftKeepsTheUsersFilesWhenTheModeChanges() async throws {
        let report: Data = Data("quarterly".utf8)
        let original: Data = Data("invoice".utf8)
        for mode in [QuickReplyMode.reply, .forward] {
            for restores in [true, false] {
                let name: String = "\(mode), restored: \(restores)"
                let (service, model): (FakeMailService, AppModel) = await makeModel()
                service.setAttachments([AttachmentFile(filename: "invoice.pdf", mime: "application/pdf", data: original)], for: 3)
                await model.openQuickReply(mode, to: 3)
                var quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
                quick.setUserText("With a file")
                quick.compose.attach([IncomingFile(filename: "report.txt", mime: "text/plain", data: report)])
                if mode == .forward {
                    quick.compose.attach([IncomingFile(filename: "invoice.pdf", mime: "application/pdf", data: original)])
                }
                XCTAssertEqual(quick.compose.draft.attachments.count, mode == .forward ? 3 : 1, name)
                await quick.compose.saveNow()
                await model.refreshDrafts()
                if restores {
                    await model.open(4)
                    XCTAssertNil(model.reader.quickReply, name)
                    await model.open(1)
                    await model.loadSavedQuickReply(in: model.reader)
                    quick = try XCTUnwrap(model.reader.quickReply)
                    XCTAssertEqual(quick.compose.draft.attachments.count, mode == .forward ? 3 : 1, name)
                    await model.openQuickReply(nil)
                }
                await model.setQuickReplyMode(mode == .forward ? .reply : .replyAll)
                await model.sendQuickReply()

                let files: [DraftFile] = try XCTUnwrap(service.sentDrafts.last).attachments
                XCTAssertEqual(files.map(\.filename), mode == .forward ? ["report.txt", "invoice.pdf"] : ["report.txt"], name)
                XCTAssertEqual(files.map(\.data), mode == .forward ? [report, original] : [report], name)
            }
        }
    }
}
