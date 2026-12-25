import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The reading font and size reaching the rendered mail, and "Simplify":
/// which messages are shown simplified, when the button is offered, the
/// renders the reader asks for, and print.
@MainActor
final class SimplifyTests: XCTestCase {
    /// Put the app-wide reading style back to the standard one.
    override func tearDown() async throws {
        await MainActor.run { ActiveReadingStyle.shared.apply(.standard) }
        try await super.tearDown()
    }

    /// A fake core with three inbox messages; message 2 is plain text.
    ///
    /// - Returns: The service.
    private func service() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10)
        service.setPlainText(2)
        return service
    }

    /// A loaded model over a fake core.
    ///
    /// - Parameters:
    ///   - service: The fake core.
    ///   - preferences: Where the preferences live.
    ///   - printer: Receives the print jobs.
    /// - Returns: The model with the inbox selected.
    private func makeApp(
        service: FakeMailService, preferences: MemoryPreferences = MemoryPreferences(), printer: MailPrinting? = nil
    ) async -> AppModel {
        let environment: AppEnvironment
        if let printer {
            environment = AppEnvironment(
                preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, printer: printer)
        } else {
            environment = AppEnvironment(
                preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {})
        }
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: environment
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        return model
    }

    /// The loaded body of a reader's message.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - reader: The reader.
    /// - Returns: The body.
    private func body(_ id: UInt64, in reader: ReaderModel) throws -> RenderedBody {
        let message: ThreadMessage = try XCTUnwrap(reader.state.messages.first { $0.id == id })
        guard case .loaded(let body) = message.body else {
            XCTFail("the body of \(id) is not loaded")
            throw CancellationError()
        }
        return body
    }

    // MARK: Reading style

    /// The standard style adds nothing to a document.
    func testStandardStyleIsEmpty() {
        XCTAssertEqual(ReadingStyle.standard.style, "")
        XCTAssertNil(ReadingStyle.standard.fontStack)
        XCTAssertEqual(ReadingStyle(fontFamily: nil, textSize: 15).style, "")
    }

    /// A family is quoted and ends in the system font; New York is the
    /// system's serif; the size is in pixels; only what differs is written.
    func testStyleDefinesTheCustomProperties() {
        XCTAssertEqual(
            ReadingStyle(fontFamily: "Georgia", textSize: 15).style,
            "<style id=\"rimu-reading\">:root{--rimu-font:\"Georgia\",-apple-system,system-ui,sans-serif;}</style>")
        XCTAssertEqual(
            ReadingStyle(fontFamily: nil, textSize: 18).style,
            "<style id=\"rimu-reading\">:root{--rimu-font-size:18px;}</style>")
        XCTAssertEqual(
            ReadingStyle(fontFamily: "New York", textSize: 13).style,
            "<style id=\"rimu-reading\">:root{--rimu-font:ui-serif,\"New York\",serif;--rimu-font-size:13px;}</style>")
    }

    /// A family name cannot end the declaration or the style element.
    func testFamilyNameCannotLeaveTheDeclaration() {
        let style: String = ReadingStyle(fontFamily: "A\";}</style><b>{\\", textSize: 15).style
        XCTAssertEqual(style, "<style id=\"rimu-reading\">:root{--rimu-font:\"A/styleb\",-apple-system,system-ui,sans-serif;}</style>")
        XCTAssertNil(ReadingStyle(fontFamily: "\"<>", textSize: 15).fontStack)
    }

    /// The settings apply their font and size to the style the web views
    /// read, at start and on every change.
    func testSettingsApplyTheStyle() {
        let store: MemoryPreferences = MemoryPreferences()
        let reading: ReadingSettings = ReadingSettings(store: store)
        XCTAssertEqual(ActiveReadingStyle.shared.style, .standard)
        reading.fontFamily = "Charter"
        XCTAssertEqual(ActiveReadingStyle.shared.style, ReadingStyle(fontFamily: "Charter", textSize: 15))
        reading.textSize = 17
        XCTAssertEqual(ActiveReadingStyle.shared.style, ReadingStyle(fontFamily: "Charter", textSize: 17))
        ActiveReadingStyle.shared.apply(.standard)
        _ = ReadingSettings(store: store)
        XCTAssertEqual(ActiveReadingStyle.shared.style, ReadingStyle(fontFamily: "Charter", textSize: 17), "a stored style is applied at start")
    }

    /// The accent colour reaches the mail for the simplified body's links.
    func testThemeStyleCarriesTheAccent() {
        let style: String = ThemeStyle.style(for: BuiltInThemes.arctic, onPaper: false)
        XCTAssertTrue(style.contains("--rimu-text-accent:"), style)
    }

    // MARK: Choices

    /// Without a choice of its own a message follows the setting, live; its
    /// button switches that message only, whatever the setting is.
    func testChoicesFollowTheSettingUntilAMessageChooses() {
        var setting: Bool = false
        let choices: SimplifiedChoices = SimplifiedChoices(simplifiesByDefault: { setting })
        XCTAssertFalse(choices.isSimplified(1))
        choices.toggle(1)
        XCTAssertTrue(choices.isSimplified(1))
        XCTAssertFalse(choices.isSimplified(2), "the other message is untouched")

        setting = true
        XCTAssertTrue(choices.isSimplified(2), "the setting applies at once")
        choices.toggle(2)
        XCTAssertFalse(choices.isSimplified(2), "shown as sent although the setting simplifies")
        choices.toggle(1)
        XCTAssertFalse(choices.isSimplified(1))
        XCTAssertTrue(choices.isSimplified(3))
    }

    /// The button's titles.
    func testButtonTitles() {
        XCTAssertEqual(SimplifiedChoices.toggleTitle(isSimplified: false), "Simplify")
        XCTAssertEqual(SimplifiedChoices.toggleTitle(isSimplified: true), "Show Original")
    }

    /// The button is offered for loaded HTML mail only, and a document that
    /// is not the one asked for must be rendered again.
    func testButtonIsOfferedForHtmlMailOnly() throws {
        let fake: FakeMailService = service()
        let html: RenderedBody = try fake.renderMessageLaidOut(messageId: 1, allowRemote: false, terms: [], layout: .asSent)
        let simple: RenderedBody = try fake.renderMessageLaidOut(messageId: 1, allowRemote: false, terms: [], layout: .simplified)
        let plain: RenderedBody = try fake.renderMessageLaidOut(messageId: 2, allowRemote: false, terms: [], layout: .simplified)
        XCTAssertTrue(simple.simplified)
        XCTAssertFalse(plain.simplified)

        XCTAssertNil(SimplifiedChoices.buttonState(body: nil, wantsSimplified: true))
        XCTAssertNil(SimplifiedChoices.buttonState(body: plain, wantsSimplified: true), "plain text has no layout to drop")
        XCTAssertEqual(SimplifiedChoices.buttonState(body: html, wantsSimplified: false), false)
        XCTAssertEqual(SimplifiedChoices.buttonState(body: html, wantsSimplified: true), true)

        XCTAssertFalse(SimplifiedChoices.needsOtherLayout(body: nil, wantsSimplified: true))
        XCTAssertFalse(SimplifiedChoices.needsOtherLayout(body: plain, wantsSimplified: true))
        XCTAssertFalse(SimplifiedChoices.needsOtherLayout(body: html, wantsSimplified: false))
        XCTAssertTrue(SimplifiedChoices.needsOtherLayout(body: html, wantsSimplified: true))
        XCTAssertTrue(SimplifiedChoices.needsOtherLayout(body: simple, wantsSimplified: false))
        XCTAssertFalse(SimplifiedChoices.needsOtherLayout(body: simple, wantsSimplified: true))
    }

    // MARK: Reader

    /// A message opens as sent; its button renders it again simplified and
    /// back, keeping the body loaded; another message is not affected.
    func testButtonRendersTheMessageAgain() async throws {
        let fake: FakeMailService = service()
        let model: AppModel = await makeApp(service: fake)
        await model.show(1, markRead: false)
        XCTAssertFalse(try body(1, in: model.reader).simplified)
        XCTAssertTrue(try body(1, in: model.reader).isHtml)
        XCTAssertTrue(fake.laidOutRenders.isEmpty, "as sent is the plain render")

        model.simplified.toggle(1)
        await model.reader.renderAgain(1)
        XCTAssertTrue(try body(1, in: model.reader).simplified)
        XCTAssertTrue(try body(1, in: model.reader).document.hasPrefix("[simple]"))
        XCTAssertEqual(fake.laidOutRenders.map(\.id), [1])

        model.simplified.toggle(1)
        await model.reader.renderAgain(1)
        XCTAssertFalse(try body(1, in: model.reader).simplified)

        await model.show(3, markRead: false)
        XCTAssertFalse(try body(3, in: model.reader).simplified)
    }

    /// With "Simplify emails" on, mail opens simplified, plain text stays as
    /// it is, and a message's button shows that one as sent.
    func testSettingSimplifiesEveryHtmlMessage() async throws {
        let fake: FakeMailService = service()
        let model: AppModel = await makeApp(service: fake)
        model.reading.simplifiesEmails = true

        await model.show(1, markRead: false)
        XCTAssertTrue(try body(1, in: model.reader).simplified)
        await model.show(2, markRead: false)
        XCTAssertFalse(try body(2, in: model.reader).simplified)
        XCTAssertNil(
            SimplifiedChoices.buttonState(body: try body(2, in: model.reader), wantsSimplified: model.simplified.isSimplified(2)))

        await model.show(3, markRead: false)
        model.simplified.toggle(3)
        await model.reader.renderAgain(3)
        XCTAssertFalse(try body(3, in: model.reader).simplified)
        XCTAssertFalse(try body(3, in: model.reader).document.hasPrefix("[simple]"))
    }

    /// A simplified hit keeps the search words marked.
    func testSimplifiedRenderKeepsTheSearchWords() async throws {
        let fake: FakeMailService = service()
        let model: AppModel = await makeApp(service: fake)
        model.reading.simplifiesEmails = true
        fake.setSearchHits("invoice", [3])
        model.updateSearch("invoice")
        await model.searchTask?.value
        await model.show(3, markRead: false)
        XCTAssertEqual(fake.laidOutRenders.last?.id, 3)
        XCTAssertEqual(fake.laidOutRenders.last?.terms, ["invoice"])
        XCTAssertEqual(fake.laidOutRenders.last?.layout, .simplified)
    }

    /// A translated message is translated in the layout it is shown in.
    func testTranslationKeepsTheLayout() async throws {
        let fake: FakeMailService = service()
        fake.languagesByMessage = [1: "ru"]
        _ = try fake.downloadTranslationModels(from: "ru", to: "en", progress: { _, _ in })
        var simplifies: Bool = true
        let reader: ReaderModel = ReaderModel(
            service: fake, translationTarget: { "en" }, simplifies: { _ in simplifies })
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        try await reader.translate(1)
        XCTAssertEqual(fake.laidOutRenders.last?.layout, .simplified)
        XCTAssertTrue(try body(1, in: reader).document.hasPrefix("[ru>en][simple]"))

        simplifies = false
        await reader.renderAgain(1)
        XCTAssertEqual(fake.laidOutRenders.last?.layout, .asSent)
        XCTAssertTrue(try body(1, in: reader).document.hasPrefix("[ru>en]<"), "still translated, as sent")
    }

    /// A message that is not loaded is left alone by `renderAgain`.
    func testRenderAgainLeavesOtherMessagesAlone() async {
        let fake: FakeMailService = service()
        let model: AppModel = await makeApp(service: fake)
        await model.show(1, markRead: false)
        let renders: Int = fake.renderRequests.count
        await model.reader.renderAgain(3)
        XCTAssertEqual(fake.renderRequests.count, renders)
    }

    // MARK: Print

    /// Records the jobs it is given.
    private final class RecordingPrinter: MailPrinting {
        /// The jobs printed, in order.
        var jobs: [PrintJob] = []

        /// Record a job.
        ///
        /// - Parameters:
        ///   - job: The job.
        ///   - loader: Unused.
        /// - Returns: `true`.
        func print(_ job: PrintJob, loader: @escaping CIDSchemeHandler.Loader) async -> Bool {
            jobs.append(job)
            return true
        }
    }

    /// A core-shaped document around a fragment.
    ///
    /// - Parameters:
    ///   - fragment: The body fragment.
    ///   - bodyTag: The opening body tag.
    /// - Returns: The document.
    private func coreDocument(_ fragment: String, bodyTag: String = "<body>") -> String {
        "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n"
            + "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid:\">\n"
            + "<style id=\"rimu-base\">img{max-width:100%}</style>\n</head>\n\(bodyTag)\n\(fragment)\n</body>\n</html>\n"
    }

    /// Print asks for the layout the message has on screen.
    func testPrintUsesTheLayoutOnScreen() async throws {
        let fake: FakeMailService = service()
        fake.setDocument(coreDocument("<p>Body 1</p>"), for: 1)
        let printer: RecordingPrinter = RecordingPrinter()
        let model: AppModel = await makeApp(service: fake, printer: printer)
        await model.open(1)
        await model.perform(.print)
        XCTAssertEqual(fake.laidOutRenders.last?.layout, .asSent)

        model.simplified.toggle(1)
        await model.perform(.print)
        XCTAssertEqual(fake.laidOutRenders.last?.layout, .simplified)
        XCTAssertEqual(printer.jobs.count, 2)
    }

    /// A simplified body keeps its classes on paper, alone and in a
    /// conversation, and the page carries the reading font but not its size.
    func testPrintedPageKeepsTheSimplifiedBodyAndTheFont() throws {
        ActiveReadingStyle.shared.apply(ReadingStyle(fontFamily: "Georgia", textSize: 20))
        let document: String = coreDocument("<p>Hello</p>", bodyTag: "<body class=\"rimu-text rimu-simple\">")
        let parts: CoreDocumentParts = try XCTUnwrap(CoreDocumentParts.split(document))
        XCTAssertTrue(parts.isSimplified)
        XCTAssertEqual(parts.bodyClass, "rimu-text rimu-simple")
        XCTAssertEqual(CoreDocumentParts.split(coreDocument("x", bodyTag: "<body class=\"rimu-text\">"))?.bodyClass, "rimu-text")
        XCTAssertNil(try XCTUnwrap(CoreDocumentParts.split(coreDocument("x"))).bodyClass)

        let message: PrintedMessage = PrintedMessage(
            id: 1, from: [Person(name: "Anna", email: "anna@example.com")], to: [], cc: [], date: 1_796_394_720,
            attachments: [], document: document, remoteLoaded: false)
        let one: PrintJob = try XCTUnwrap(PrintDocument.job(subject: "S", messages: [message], scope: .message))
        XCTAssertTrue(one.html.contains("<body class=\"rimu-text rimu-simple\">"))
        XCTAssertTrue(one.html.contains("--rimu-font:\"Georgia\""))
        XCTAssertFalse(one.html.contains("--rimu-font-size"))
        let all: PrintJob = try XCTUnwrap(PrintDocument.job(subject: "S", messages: [message, message], scope: .conversation))
        XCTAssertTrue(all.html.contains("<div class=\"rimu-print-body rimu-text rimu-simple\">"))
    }
}
