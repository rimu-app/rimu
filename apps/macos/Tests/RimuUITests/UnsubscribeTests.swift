import XCTest

@testable import RimuCore
@testable import RimuUI

/// "Unsubscribe" in a message's sender row: the link, its popover's
/// wording, the three ways to leave a list, and what is remembered.
@MainActor
final class UnsubscribeTests: XCTestCase {
    /// The account's Inbox.
    private let inbox: Int64 = 10
    /// The list's sender.
    private let sender: String = "hello@northside.example"

    /// An offer from the list's sender to the user's address.
    ///
    /// - Parameters:
    ///   - method: How the list can be left.
    ///   - senderVerified: Whether the mail provider confirmed the sender.
    /// - Returns: The offer.
    private func offer(_ method: UnsubscribeMethod, senderVerified: Bool = true) -> UnsubscribeOffer {
        UnsubscribeOffer(sender: sender, ownAddress: "gleb@personal.example", method: method, senderVerified: senderVerified)
    }

    /// A fake with messages 1 to 3 in one Inbox.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@personal.example")
        service.addMailbox(id: inbox, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: inbox)
        return service
    }

    /// Build a model over a fake; pages it opens are collected in `opened`.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - opened: Receives the pages the model opens in the browser.
    /// - Returns: The model with the initial state loaded.
    private func makeModel(_ service: FakeMailService, opened: PageLog = PageLog()) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            openURL: { opened.urls.append($0) }
        )
        await model.loadInitialState()
        return model
    }

    /// The pages a model opened in the browser.
    @MainActor
    final class PageLog {
        /// The pages, in order.
        var urls: [URL] = []
    }

    // MARK: Wording

    /// The popover's sentence and button for each way, as drawn.
    func testPopoverWording() {
        let oneClick: UnsubscribeOffer = offer(.oneClick(host: "northside.example"))
        XCTAssertEqual(
            UnsubscribeText.sentence(for: oneClick),
            "Rimu will ask northside.example to stop sending this list to gleb@personal.example.")
        XCTAssertEqual(UnsubscribeText.button(for: oneClick), "Unsubscribe")
        let email: UnsubscribeOffer = offer(.email(address: "leave@northside.example"))
        XCTAssertEqual(
            UnsubscribeText.sentence(for: email),
            "Rimu will send an unsubscribe email to leave@northside.example from gleb@personal.example.")
        XCTAssertEqual(UnsubscribeText.button(for: email), "Send Email")
        let page: UnsubscribeOffer = offer(.webPage(url: "https://northside.example/leave", host: "northside.example"))
        XCTAssertEqual(
            UnsubscribeText.sentence(for: page),
            "This list can only be left on its web page at northside.example. It opens in your browser.")
        XCTAssertEqual(UnsubscribeText.button(for: page), "Open Page")
        XCTAssertEqual(UnsubscribeText.heading, "UNSUBSCRIBE")
        XCTAssertEqual(UnsubscribeText.link, "Unsubscribe")
        XCTAssertEqual(UnsubscribeText.requested, "Unsubscribe requested")
    }

    /// The popover's warning for a sender the mail provider did not confirm, for each way, as drawn.
    func testAnUnconfirmedSenderIsWarnedAboutForEachWay() {
        let unconfirmed: String = "Your mail provider couldn’t confirm this message is from hello@northside.example."
        let request: String = "\(unconfirmed) Unsubscribing shows the sender that your address is in use."
        let methods: [(UnsubscribeMethod, String)] = [
            (.oneClick(host: "northside.example"), request),
            (.email(address: "leave@northside.example"), request),
            (
                .webPage(url: "https://northside.example/leave", host: "northside.example"),
                "\(unconfirmed) Check the page’s address before you type anything there."
            ),
        ]
        for (method, warning) in methods {
            XCTAssertEqual(UnsubscribeText.senderWarning(for: offer(method, senderVerified: false)), warning)
            XCTAssertNil(UnsubscribeText.senderWarning(for: offer(method)), "a confirmed sender needs no warning")
            // The sentence and the button are the same either way.
            XCTAssertEqual(
                UnsubscribeText.sentence(for: offer(method, senderVerified: false)), UnsubscribeText.sentence(for: offer(method)))
            XCTAssertEqual(
                UnsubscribeText.button(for: offer(method, senderVerified: false)), UnsubscribeText.button(for: offer(method)))
        }
    }

    /// An unconfirmed sender has the same link, and its request is sent and remembered like any other.
    func testAnUnconfirmedSenderIsOfferedAndUnsubscribedFromLikeAnyOther() async {
        let service: FakeMailService = makeService()
        let unconfirmed: UnsubscribeOffer = offer(.oneClick(host: "northside.example"), senderVerified: false)
        service.setUnsubscribeOffer(unconfirmed, for: 1)
        let model: AppModel = await makeModel(service)
        await model.unsubscribe.loadOffer(for: 1)
        XCTAssertEqual(model.unsubscribe.state(for: 1), .link(unconfirmed))
        await model.open(1)
        model.reader.toggleUnsubscribe(for: 1)
        XCTAssertFalse(service.calls.contains("unsubscribeOneClick"), "nothing is sent before the button")

        await model.unsubscribe(from: FakeMailService.row(id: 1, read: true), in: model.reader)

        XCTAssertEqual(service.unsubscribeRequestedList, [sender])
        XCTAssertEqual(model.unsubscribe.state(for: 1), .requested)
    }

    // MARK: Link

    /// A message shows the link only when the core offers it; nothing is sent by showing it or opening the popover.
    func testTheLinkFollowsTheOffer() async {
        let service: FakeMailService = makeService()
        service.setUnsubscribeOffer(offer(.oneClick(host: "northside.example")), for: 1)
        let model: AppModel = await makeModel(service)

        XCTAssertNil(model.unsubscribe.state(for: 1), "not asked about yet")
        await model.unsubscribe.loadOffer(for: 1)
        await model.unsubscribe.loadOffer(for: 2)
        XCTAssertEqual(model.unsubscribe.state(for: 1), .link(offer(.oneClick(host: "northside.example"))))
        XCTAssertNil(model.unsubscribe.state(for: 2), "no offer, no link")

        await model.open(1)
        model.reader.toggleUnsubscribe(for: 1)
        XCTAssertEqual(model.reader.unsubscribePopover, 1)
        model.reader.toggleWhy(for: 1)
        XCTAssertNil(model.reader.unsubscribePopover, "one popover at a time")
        model.reader.toggleUnsubscribe(for: 1)
        XCTAssertNil(model.reader.whyPopover)
        model.reader.closeUnsubscribe()
        XCTAssertNil(model.reader.unsubscribePopover)
        XCTAssertFalse(service.calls.contains("unsubscribeOneClick"))
        XCTAssertEqual(service.unsubscribeRequestedList, [])
    }

    // MARK: One-click

    /// The button sends the one-click request: the link becomes "Unsubscribe requested", for every
    /// message of that sender, and the bar says so without Undo.
    func testOneClickMarksTheSenderAndSaysSo() async {
        let service: FakeMailService = makeService()
        service.setUnsubscribeOffer(offer(.oneClick(host: "northside.example")), for: 1)
        service.setUnsubscribeOffer(offer(.email(address: "leave@northside.example")), for: 2)
        let model: AppModel = await makeModel(service)
        await model.unsubscribe.loadOffer(for: 1)
        await model.unsubscribe.loadOffer(for: 2)
        await model.open(1)
        model.reader.toggleUnsubscribe(for: 1)

        await model.unsubscribe(from: FakeMailService.row(id: 1, read: true), in: model.reader)

        XCTAssertNil(model.reader.unsubscribePopover)
        XCTAssertEqual(service.unsubscribeRequestedList, [sender])
        XCTAssertEqual(model.unsubscribe.state(for: 1), .requested)
        XCTAssertEqual(model.unsubscribe.state(for: 2), .requested, "other mail from the sender")
        XCTAssertEqual(model.undo.offer?.label, "Unsubscribe request sent")
        if let bar = model.undo.offer {
            XCTAssertFalse(UndoToastStyle.offersUndo(bar))
            XCTAssertEqual(UndoToastStyle(offer: bar).icon, .check)
        }
        await model.perform(.undo)
        XCTAssertEqual(service.unsubscribeRequestedList, [sender], "nothing to take back")

        await model.unsubscribe(from: FakeMailService.row(id: 1, read: true), in: model.reader)
        XCTAssertEqual(service.calls.filter { $0 == "unsubscribeOneClick" }.count, 1, "not asked twice")
    }

    /// A request that fails marks nothing and says so.
    func testAFailedRequestMarksNothing() async {
        let service: FakeMailService = makeService()
        service.setUnsubscribeOffer(offer(.oneClick(host: "northside.example")), for: 1)
        service.failUnsubscribe(with: RimuError.Network(message: "the server answered 500"))
        let model: AppModel = await makeModel(service)
        await model.unsubscribe.loadOffer(for: 1)

        await model.unsubscribe(from: FakeMailService.row(id: 1, read: true), in: model.reader)

        XCTAssertEqual(model.unsubscribe.state(for: 1), .link(offer(.oneClick(host: "northside.example"))))
        XCTAssertNil(model.undo.offer)
        XCTAssertTrue(model.notice?.hasPrefix("Unsubscribe failed:") ?? false)
        XCTAssertTrue(model.unsubscribe.sending.isEmpty)
    }

    /// While the one-click request runs the popover stays open and shows it; a second press does nothing.
    func testThePopoverStaysOpenWhileTheRequestRuns() async {
        let service: FakeMailService = makeService()
        service.setUnsubscribeOffer(offer(.oneClick(host: "northside.example")), for: 1)
        let model: AppModel = await makeModel(service)
        await model.unsubscribe.loadOffer(for: 1)
        await model.open(1)
        model.reader.toggleUnsubscribe(for: 1)
        XCTAssertEqual(model.unsubscribe.popoverPhase(for: 1, failed: model.reader.unsubscribeFailed), .confirm)

        service.holdUnsubscribe()
        let row: MessageRow = FakeMailService.row(id: 1, read: true)
        let request: Task<Void, Never> = Task { await model.unsubscribe(from: row, in: model.reader) }
        for _ in 0..<200 where !model.unsubscribe.sending.contains(1) {
            await Task.yield()
        }

        XCTAssertEqual(model.reader.unsubscribePopover, 1, "still open")
        XCTAssertEqual(model.unsubscribe.popoverPhase(for: 1, failed: model.reader.unsubscribeFailed), .sending)
        XCTAssertNil(model.undo.offer)
        await model.unsubscribe(from: row, in: model.reader)
        XCTAssertEqual(model.reader.unsubscribePopover, 1, "a press while sending changes nothing")

        service.releaseUnsubscribe()
        await request.value
        XCTAssertNil(model.reader.unsubscribePopover, "closed once the list answered")
        XCTAssertEqual(model.unsubscribe.state(for: 1), .requested)
        XCTAssertEqual(model.undo.offer?.label, "Unsubscribe request sent")
        XCTAssertEqual(service.calls.filter { $0 == "unsubscribeOneClick" }.count, 1)
    }

    /// A request that fails while the popover is open is reported there, with "Try Again"; trying again can succeed.
    func testAFailureIsShownInThePopoverAndCanBeTriedAgain() async {
        let service: FakeMailService = makeService()
        service.setUnsubscribeOffer(offer(.oneClick(host: "northside.example")), for: 1)
        service.failUnsubscribe(with: RimuError.Network(message: "request failed"))
        let model: AppModel = await makeModel(service)
        await model.unsubscribe.loadOffer(for: 1)
        await model.open(1)
        model.reader.toggleUnsubscribe(for: 1)
        let row: MessageRow = FakeMailService.row(id: 1, read: true)

        await model.unsubscribe(from: row, in: model.reader)

        XCTAssertEqual(model.reader.unsubscribePopover, 1, "still open")
        XCTAssertTrue(model.reader.unsubscribeFailed)
        XCTAssertEqual(model.unsubscribe.popoverPhase(for: 1, failed: model.reader.unsubscribeFailed), .failed)
        XCTAssertNil(model.notice, "said in the popover, not in the bar")
        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(model.unsubscribe.state(for: 1), .link(offer(.oneClick(host: "northside.example"))))
        XCTAssertEqual(service.unsubscribeRequestedList, [])

        service.failUnsubscribe(with: nil)
        await model.unsubscribe(from: row, in: model.reader)

        XCTAssertNil(model.reader.unsubscribePopover)
        XCTAssertFalse(model.reader.unsubscribeFailed)
        XCTAssertEqual(model.unsubscribe.state(for: 1), .requested)
        XCTAssertEqual(model.undo.offer?.label, "Unsubscribe request sent")
    }

    /// A failure belongs to the popover it happened in: closing it, or opening another popover, forgets it.
    func testClosingThePopoverForgetsTheFailure() async {
        let service: FakeMailService = makeService()
        service.setUnsubscribeOffer(offer(.oneClick(host: "northside.example")), for: 1)
        service.failUnsubscribe(with: RimuError.Network(message: "request failed"))
        let model: AppModel = await makeModel(service)
        await model.unsubscribe.loadOffer(for: 1)
        await model.open(1)
        let row: MessageRow = FakeMailService.row(id: 1, read: true)

        model.reader.toggleUnsubscribe(for: 1)
        await model.unsubscribe(from: row, in: model.reader)
        XCTAssertTrue(model.reader.unsubscribeFailed)
        model.reader.closeUnsubscribe()
        XCTAssertFalse(model.reader.unsubscribeFailed)
        model.reader.toggleUnsubscribe(for: 1)
        XCTAssertEqual(model.unsubscribe.popoverPhase(for: 1, failed: model.reader.unsubscribeFailed), .confirm)

        await model.unsubscribe(from: row, in: model.reader)
        XCTAssertTrue(model.reader.unsubscribeFailed)
        model.reader.toggleWhy(for: 1)
        XCTAssertFalse(model.reader.unsubscribeFailed)
    }

    /// A request whose popover was closed before it failed is reported in the bar.
    func testAFailureAfterThePopoverClosedGoesToTheBar() async {
        let service: FakeMailService = makeService()
        service.setUnsubscribeOffer(offer(.oneClick(host: "northside.example")), for: 1)
        service.failUnsubscribe(with: RimuError.Network(message: "request failed"))
        let model: AppModel = await makeModel(service)
        await model.unsubscribe.loadOffer(for: 1)
        await model.open(1)
        model.reader.toggleUnsubscribe(for: 1)
        service.holdUnsubscribe()
        let row: MessageRow = FakeMailService.row(id: 1, read: true)
        let request: Task<Void, Never> = Task { await model.unsubscribe(from: row, in: model.reader) }
        for _ in 0..<200 where !model.unsubscribe.sending.contains(1) {
            await Task.yield()
        }

        model.reader.closeUnsubscribe()
        service.releaseUnsubscribe()
        await request.value

        XCTAssertNil(model.reader.unsubscribePopover)
        XCTAssertFalse(model.reader.unsubscribeFailed)
        XCTAssertTrue(model.notice?.hasPrefix("Unsubscribe failed:") ?? false)
    }

    /// The wording of the popover while sending and after a failure, as drawn.
    func testSendingAndFailureWording() {
        XCTAssertEqual(UnsubscribeText.sending, "Unsubscribing…")
        XCTAssertEqual(UnsubscribeText.tryAgain, "Try Again")
        XCTAssertEqual(
            UnsubscribeText.failed(host: "northside.example"), "Couldn’t reach northside.example. You are still subscribed.")
    }

    /// The popover button's look: busy before pressed before hovered, with the fills as drawn.
    func testThePopoverButtonLooks() {
        typealias Style = PopoverButtonStyle
        XCTAssertEqual(Style.look(isBusy: false, hovering: false, pressed: false), .resting)
        XCTAssertEqual(Style.look(isBusy: false, hovering: true, pressed: false), .hovered)
        XCTAssertEqual(Style.look(isBusy: false, hovering: true, pressed: true), .pressed)
        XCTAssertEqual(Style.look(isBusy: true, hovering: true, pressed: true), .busy)
        XCTAssertEqual(Style.fill(for: .resting), Palette.surface)
        XCTAssertEqual(Style.fill(for: .hovered), Palette.hover)
        XCTAssertEqual(Style.fill(for: .pressed), Palette.selected)
        XCTAssertEqual(Style.fill(for: .busy), Palette.inset)
        XCTAssertEqual(Style.text(for: .busy), Palette.textTertiary)
        for look in [Style.Look.resting, .hovered, .pressed] {
            XCTAssertEqual(Style.text(for: look), Palette.textPrimary)
        }
    }

    // MARK: Email

    /// "Send Email" queues the email with the undo-send delay; Undo cancels it and brings the link back.
    func testTheEmailIsQueuedAndUndoBringsTheLinkBack() async {
        let service: FakeMailService = makeService()
        let email: UnsubscribeOffer = offer(.email(address: "leave@northside.example"))
        service.setUnsubscribeOffer(email, for: 1)
        let model: AppModel = await makeModel(service)
        model.general.undoSendSeconds = 10
        await model.unsubscribe.loadOffer(for: 1)
        var row: MessageRow = FakeMailService.row(id: 1, read: true)
        row.mailboxId = inbox

        await model.unsubscribe(from: row, in: model.reader)

        XCTAssertEqual(service.unsubscribeDelays, [10])
        XCTAssertEqual(model.unsubscribe.state(for: 1), .requested)
        XCTAssertEqual(model.undo.offer?.label, "Unsubscribe email sent")
        XCTAssertEqual(model.undo.offer?.isSend, true, "Undo only while the delay runs")
        if let bar = model.undo.offer {
            XCTAssertTrue(UndoToastStyle.offersUndo(bar))
            XCTAssertEqual(UndoToastStyle(offer: bar).icon, .check)
            XCTAssertFalse(UndoToastStyle.showsInSettings(bar))
        }

        await model.perform(.undo)

        XCTAssertEqual(service.cancelledSends, [901])
        XCTAssertEqual(service.unsubscribeRequestedList, [])
        XCTAssertEqual(model.unsubscribe.state(for: 1), .link(email))
    }

    /// With no undo-send delay the bar has no Undo.
    func testWithoutADelayTheEmailBarHasNoUndo() async {
        let service: FakeMailService = makeService()
        service.setUnsubscribeOffer(offer(.email(address: "leave@northside.example")), for: 1)
        let model: AppModel = await makeModel(service)
        model.general.undoSendSeconds = 0
        await model.unsubscribe.loadOffer(for: 1)

        await model.unsubscribe(from: FakeMailService.row(id: 1, read: true), in: model.reader)

        XCTAssertEqual(service.unsubscribeDelays, [0])
        XCTAssertEqual(model.undo.offer?.label, "Unsubscribe email sent")
        XCTAssertEqual(model.undo.offer.map(UndoToastStyle.offersUndo), false)
        XCTAssertEqual(model.unsubscribe.state(for: 1), .requested)
    }

    // MARK: Web page

    /// "Open Page" opens the https page in the browser, shows no bar and marks nothing.
    func testTheWebPageOpensAndMarksNothing() async {
        let service: FakeMailService = makeService()
        let page: UnsubscribeOffer = offer(.webPage(url: "https://northside.example/leave?u=1", host: "northside.example"))
        service.setUnsubscribeOffer(page, for: 1)
        service.setUnsubscribeOffer(offer(.webPage(url: "http://northside.example/leave", host: "northside.example")), for: 2)
        let opened: PageLog = PageLog()
        let model: AppModel = await makeModel(service, opened: opened)
        await model.unsubscribe.loadOffer(for: 1)
        await model.unsubscribe.loadOffer(for: 2)

        await model.unsubscribe(from: FakeMailService.row(id: 1, read: true), in: model.reader)
        await model.unsubscribe(from: FakeMailService.row(id: 2, read: true), in: model.reader)

        XCTAssertEqual(opened.urls.map(\.absoluteString), ["https://northside.example/leave?u=1"], "never a page that is not https")
        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(model.unsubscribe.state(for: 1), .link(page))
        XCTAssertEqual(service.unsubscribeRequestedList, [])
    }

    // MARK: Remembered

    /// A request to `Rémi@` says nothing about `rémi@`.
    func testARequestIsRememberedForTheMailbox() async {
        let unsubscribe: UnsubscribeModel = UnsubscribeModel(service: FakeMailService())
        for (id, sender) in [(1, "Rémi@example.test"), (2, "rémi@example.test")] as [(UInt64, String)] {
            unsubscribe.offers[id] = UnsubscribeOffer(
                sender: sender, ownAddress: "me@example.com", method: .email(address: "leave@example.test"), senderVerified: true)
        }
        unsubscribe.mark("Rémi@Example.test", requested: true)
        XCTAssertEqual(unsubscribe.state(for: 1), .requested)
        XCTAssertNotEqual(unsubscribe.state(for: 2), .requested)
        unsubscribe.mark("rémi@example.test", requested: false)
        XCTAssertEqual(unsubscribe.state(for: 1), .requested)
        unsubscribe.mark("Rémi@example.test", requested: false)
        XCTAssertNotEqual(unsubscribe.state(for: 1), .requested)
    }

    /// The senders a request went to are read at start, in any case.
    func testRequestedSendersAreReadAtStart() async throws {
        let service: FakeMailService = makeService()
        try service.setUnsubscribeRequested(address: "Hello@Northside.example", requested: true)
        service.setUnsubscribeOffer(offer(.oneClick(host: "northside.example")), for: 3)
        let model: AppModel = await makeModel(service)
        await model.unsubscribe.loadOffer(for: 3)
        XCTAssertEqual(model.unsubscribe.state(for: 3), .requested)
    }
}
