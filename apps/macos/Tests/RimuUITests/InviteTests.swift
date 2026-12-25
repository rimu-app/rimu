import XCTest

@testable import RimuCore
@testable import RimuUI

/// The reader's invitation card: loading, answering and its undo, a failed
/// answer, "Add to Calendar" and the "Change" menu.
@MainActor
final class InviteTests: XCTestCase {
    /// The account's Inbox.
    private let inbox: Int64 = 10

    /// An unanswered invitation.
    private let card: RimuUI.InviteCard = RimuUI.InviteCard(
        title: "Q1 roadmap review", start: .allDay(year: 2026, month: 12, day: 2), end: nil, location: "Room Kauri",
        organizerName: "Anna Petrova", guestNames: ["Tomás Ruiz"], youAreGuest: true, state: .unanswered)

    /// A fake with messages 1 to 3 in one Inbox, message 1 carrying the invitation.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@personal.example")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: inbox)
        service.setInviteCard(card, for: 1)
        return service
    }

    /// Build a model over a fake; files it opens are collected in `opened`.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - opened: Receives the files the model opens.
    /// - Returns: The model with the initial state loaded.
    private func makeModel(_ service: FakeMailService, opened: FileLog = FileLog()) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            openFile: { opened.urls.append($0) },
            openURL: { _ in XCTFail("no web page opens") }
        )
        await model.loadInitialState()
        return model
    }

    /// The files a model opened.
    @MainActor
    final class FileLog {
        /// The files, in order.
        var urls: [URL] = []
    }

    /// Message 1 as a row in the Inbox.
    private var row: MessageRow {
        var row: MessageRow = FakeMailService.row(id: 1, read: true)
        row.mailboxId = inbox
        return row
    }

    // MARK: Loading

    /// A message's card is read once; a message without one has none.
    func testTheCardLoadsOnce() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        XCTAssertNil(model.invites.card(for: 1), "not asked about yet")

        await model.invites.loadCard(for: 1)
        await model.invites.loadCard(for: 2)
        await model.invites.loadCard(for: 1)

        XCTAssertEqual(model.invites.card(for: 1), card)
        XCTAssertNil(model.invites.card(for: 2))
        XCTAssertEqual(service.calls.filter { $0 == "inviteCard" }.count, 2, "once per message")
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    // MARK: Answering

    /// Every answer queues the reply with the undo-send delay, shows its bar and reads the card again.
    func testAnsweringShowsTheBarAndReloads() async {
        for answer in RimuUI.InviteAnswer.allCases {
            let service: FakeMailService = makeService()
            service.setInviteReply(organizer: "Anna Petrova", previous: nil)
            let model: AppModel = await makeModel(service)
            model.general.undoSendSeconds = 10
            await model.invites.loadCard(for: 1)

            await model.answerInvite(answer, for: row, in: model.reader)

            XCTAssertEqual(service.inviteAnswers.map(\.answer), [answer])
            XCTAssertEqual(service.inviteAnswers.map(\.undoSeconds), [10])
            XCTAssertEqual(model.undo.offer?.label, InviteText.toast(answer, organizer: "Anna Petrova"))
            XCTAssertEqual(model.undo.offer?.isSend, true, "Undo only while the delay runs")
            if let bar = model.undo.offer {
                XCTAssertTrue(UndoToastStyle.offersUndo(bar))
                XCTAssertEqual(UndoToastStyle(offer: bar).icon, .check)
                XCTAssertFalse(UndoToastStyle.showsInSettings(bar))
            }
            XCTAssertEqual(model.invites.card(for: 1)?.state, .answered(answer), "read again")
            XCTAssertTrue(model.invites.answering.isEmpty)
        }
    }

    /// Undo cancels the queued reply, puts the earlier answer back and reads the card again.
    func testUndoCancelsTheReplyAndRestores() async {
        let service: FakeMailService = makeService()
        let previous: RimuUI.StoredInviteAnswer = RimuUI.StoredInviteAnswer(sequence: 0, answer: .declined, answeredAt: 1_700_000_000)
        service.setInviteReply(organizer: "Anna Petrova", previous: previous)
        let model: AppModel = await makeModel(service)
        model.general.undoSendSeconds = 10
        await model.invites.loadCard(for: 1)
        await model.answerInvite(.accepted, for: row, in: model.reader)

        await model.perform(.undo)

        XCTAssertEqual(service.cancelledSends, [951])
        XCTAssertEqual(service.inviteRestores.map(\.messageID), [1])
        XCTAssertEqual(service.inviteRestores.map(\.previous), [previous])
        XCTAssertEqual(model.invites.card(for: 1)?.state, .answered(.declined))
        XCTAssertNil(model.notice)
    }

    /// Undo from the bar does the same; with no earlier answer the buttons come back.
    func testUndoFromTheBarBringsTheButtonsBack() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        model.general.undoSendSeconds = 5
        await model.invites.loadCard(for: 1)
        await model.answerInvite(.maybe, for: row, in: model.reader)

        await model.undoFromBar()

        XCTAssertEqual(service.cancelledSends, [951])
        XCTAssertEqual(service.inviteRestores.count, 1)
        XCTAssertNil(service.inviteRestores.first?.previous)
        XCTAssertEqual(model.invites.card(for: 1)?.state, .unanswered)
        XCTAssertNil(model.undo.offer)
    }

    /// An Undo that is too late, or fails, changes nothing: the answer stays
    /// and its reply keeps its delivery.
    func testAnUndoThatDoesNotWork() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        model.general.undoSendSeconds = 10
        await model.invites.loadCard(for: 1)
        await model.answerInvite(.accepted, for: row, in: model.reader)
        let send: DeliveryCoordinator.Timer = .send(outboxID: 951, accountID: 1)
        XCTAssertTrue(model.delivery.pending.contains(send))

        let offer: UndoOffer = UndoOffer(
            kind: .inviteAnswer(outboxID: 951, messageID: 1, previous: nil), label: "", accountID: 1)
        service.failInviteUndo(with: RimuError.Storage(message: "database is locked"))
        await model.startUndo(of: offer).value
        XCTAssertEqual(model.notice, "Undo failed: database is locked")
        XCTAssertTrue(model.delivery.pending.contains(send), "the reply is still queued, so it still goes out")
        XCTAssertEqual(model.invites.card(for: 1)?.state, .answered(.accepted))

        service.failInviteUndo(with: nil)
        _ = try? service.cancelSend(outboxId: 951)
        await model.startUndo(of: offer).value
        XCTAssertEqual(model.notice, "Too late to undo: the message is already on its way.")
        XCTAssertEqual(model.invites.card(for: 1)?.state, .answered(.accepted))
        XCTAssertTrue(service.inviteRestores.isEmpty)
    }

    /// With no undo-send delay the bar has no Undo.
    func testWithoutADelayTheBarHasNoUndo() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        model.general.undoSendSeconds = 0
        await model.invites.loadCard(for: 1)

        await model.answerInvite(.declined, for: row, in: model.reader)

        XCTAssertEqual(service.inviteAnswers.map(\.undoSeconds), [0])
        XCTAssertEqual(model.undo.offer?.label, "Declined, reply to Anna Petrova queued")
        XCTAssertEqual(model.undo.offer.map(UndoToastStyle.offersUndo), false)
    }

    /// A failed answer changes nothing and says so.
    func testAFailedAnswerChangesNothing() async {
        let service: FakeMailService = makeService()
        service.failInviteAnswer(with: RimuError.Network(message: "offline"))
        let model: AppModel = await makeModel(service)
        await model.invites.loadCard(for: 1)

        await model.answerInvite(.accepted, for: row, in: model.reader)

        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(model.invites.card(for: 1), card)
        XCTAssertTrue(model.notice?.hasPrefix("Reply failed:") ?? false, model.notice ?? "no notice")
        XCTAssertTrue(model.invites.answering.isEmpty)
    }

    /// A message without a card is never answered.
    func testNoCardNoAnswer() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.invites.loadCard(for: 2)

        await model.answerInvite(.accepted, for: FakeMailService.row(id: 2, read: true), in: model.reader)

        XCTAssertFalse(service.calls.contains("answerInvite"))
    }

    // MARK: Add to Calendar

    /// The event is written to "<title>.ics" in a fresh folder and handed to the calendar app.
    func testAddToCalendarWritesAndOpensTheFile() async throws {
        let service: FakeMailService = makeService()
        let bytes: Data = Data("BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n".utf8)
        service.setInviteICS(bytes, for: 1)
        let opened: FileLog = FileLog()
        let model: AppModel = await makeModel(service, opened: opened)
        await model.invites.loadCard(for: 1)

        await model.addInviteToCalendar(messageID: 1)
        await model.addInviteToCalendar(messageID: 1)

        XCTAssertEqual(opened.urls.count, 2)
        let file: URL = try XCTUnwrap(opened.urls.first)
        XCTAssertEqual(file.lastPathComponent, "Q1 roadmap review.ics")
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertNotEqual(opened.urls.first?.deletingLastPathComponent(), opened.urls.last?.deletingLastPathComponent(), "a fresh folder each time")
        XCTAssertNil(model.notice)
        for url in opened.urls {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    /// Without an invitation file nothing opens.
    func testAddToCalendarWithoutAFileOpensNothing() async {
        let service: FakeMailService = makeService()
        let opened: FileLog = FileLog()
        let model: AppModel = await makeModel(service, opened: opened)

        await model.addInviteToCalendar(messageID: 1)

        XCTAssertTrue(opened.urls.isEmpty)
    }

    // MARK: Change menu

    /// "Change" opens the menu (one popover at a time), it suspends the window's keys, and choosing closes it and answers.
    func testTheChangeMenu() async {
        let service: FakeMailService = makeService()
        service.setInviteCard(RimuUI.InviteCard(title: "Q1", start: card.start, end: nil, state: .answered(.accepted)), for: 1)
        let model: AppModel = await makeModel(service)
        await model.invites.loadCard(for: 1)
        await model.open(1)

        model.reader.toggleInviteMenu(for: 1)
        XCTAssertEqual(model.reader.inviteMenu, 1)
        XCTAssertTrue(model.suspendsWindowShortcuts)
        XCTAssertTrue(WindowOverlay.inviteMenu.isOpen(in: model))
        model.reader.toggleTranslationMenu(for: 1)
        XCTAssertNil(model.reader.inviteMenu, "one popover at a time")
        model.reader.toggleInviteMenu(for: 1)
        XCTAssertNil(model.reader.translationMenu)
        model.reader.toggleInviteMenu(for: 1)
        XCTAssertNil(model.reader.inviteMenu, "a second click closes it")
        model.reader.toggleInviteMenu(for: 1)
        model.reader.closeInviteMenu()
        XCTAssertNil(model.reader.inviteMenu, "Esc or a click outside")
        XCTAssertFalse(model.suspendsWindowShortcuts)

        model.reader.toggleInviteMenu(for: 1)
        await model.answerInvite(.declined, for: row, in: model.reader)
        XCTAssertNil(model.reader.inviteMenu, "a chosen row closes it")
        XCTAssertEqual(service.inviteAnswers.map(\.answer), [.declined])
        XCTAssertEqual(model.invites.card(for: 1)?.state, .answered(.declined))
    }

    /// Another conversation closes the menu.
    func testOpeningAnotherConversationClosesTheMenu() async {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        await model.open(1)
        model.reader.toggleInviteMenu(for: 1)

        await model.open(2)

        XCTAssertNil(model.reader.inviteMenu)
    }
}
