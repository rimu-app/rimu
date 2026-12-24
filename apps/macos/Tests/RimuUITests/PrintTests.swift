import Foundation
import PDFKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Printing (Figma "20 · Print"): the printed page's document, which
/// messages a print covers, where Print is offered, and a real WebKit print
/// into a PDF.
@MainActor
final class PrintTests: XCTestCase {
    /// A document shaped like the core's (`wrap_document`).
    ///
    /// - Parameters:
    ///   - fragment: The body fragment.
    ///   - themed: Whether the body is `class="rimu-text"` (plain text, Markdown).
    ///   - remote: Whether the CSP allows remote images.
    /// - Returns: The document.
    private nonisolated static func coreDocument(_ fragment: String, themed: Bool = false, remote: Bool = false) -> String {
        let csp: String =
            remote
            ? "default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid: https: http:"
            : "default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid:"
        let body: String = themed ? "<body class=\"rimu-text\">" : "<body>"
        return "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n"
            + "<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\">\n"
            + "<style id=\"rimu-base\">img{max-width:100%}</style>\n</head>\n\(body)\n\(fragment)\n</body>\n</html>\n"
    }

    /// A printed message with sample people.
    ///
    /// - Parameters:
    ///   - id: The message id.
    ///   - fragment: Its body fragment.
    ///   - themed: Whether the body text is themed.
    ///   - remoteLoaded: Whether remote images were allowed.
    /// - Returns: The message.
    private func message(_ id: UInt64, _ fragment: String, themed: Bool = false, remoteLoaded: Bool = true) -> PrintedMessage {
        PrintedMessage(
            id: id, from: [Person(name: "Anna Petrova", email: "anna@fjordworks.example")],
            to: [Person(name: "Sa Ko", email: "sako@example.com"), Person(name: nil, email: "m@fjordworks.example")],
            cc: [], date: 1_796_394_720, attachments: [],
            document: Self.coreDocument(fragment, themed: themed, remote: remoteLoaded), remoteLoaded: remoteLoaded)
    }

    /// A fixed date text, so the tests do not depend on the Mac's locale.
    ///
    /// - Parameter seconds: The date.
    /// - Returns: "DATE <seconds>".
    private func dateText(_ seconds: Int64) -> String {
        "DATE \(seconds)"
    }

    // MARK: Document

    /// A core document comes apart into its CSP, base style, body class and fragment.
    func testCoreDocumentSplits() throws {
        let parts: CoreDocumentParts = try XCTUnwrap(
            CoreDocumentParts.split(Self.coreDocument("<p>Hi</p>", themed: true, remote: true)))
        XCTAssertTrue(parts.csp.hasSuffix("img-src data: rimu-cid: https: http:"))
        XCTAssertEqual(parts.baseStyle, "img{max-width:100%}")
        XCTAssertTrue(parts.isThemed)
        XCTAssertEqual(parts.fragment, "\n<p>Hi</p>\n")
        XCTAssertEqual(CoreDocumentParts.split(Self.coreDocument("x"))?.isThemed, false)
        XCTAssertNil(CoreDocumentParts.split("<p>Body 1</p>"), "not a core document")
    }

    /// The rows: From, To, Cc, Date, Attachments, each only with something to show.
    func testHeaderRows() {
        var printed: PrintedMessage = message(1, "x")
        printed.cc = [Person(name: "Mikkel Holm", email: "mikkel@fjordworks.example")]
        printed.attachments = [
            AttachmentInfo(filename: "receipt.pdf", mime: "application/pdf", size: 184_000),
            AttachmentInfo(filename: "", mime: "image/png", size: 1_000),
        ]
        let rows: [(label: String, value: String)] = PrintDocument.headerRows(of: printed, dateText: dateText)
        XCTAssertEqual(rows.map(\.label), ["From", "To", "Cc", "Date", "Attachments"])
        XCTAssertEqual(rows[0].value, "Anna Petrova <anna@fjordworks.example>")
        XCTAssertEqual(rows[1].value, "Sa Ko <sako@example.com>, m@fjordworks.example")
        XCTAssertEqual(rows[3].value, "DATE 1796394720")
        XCTAssertEqual(
            rows[4].value,
            "receipt.pdf (\(AttachmentFormatting.size(184_000))), Attachment (\(AttachmentFormatting.size(1_000)))")
        printed.to = []
        printed.cc = []
        printed.date = nil
        printed.attachments = []
        XCTAssertEqual(PrintDocument.headerRows(of: printed, dateText: dateText).map(\.label), ["From"])
    }

    /// One message: the header in a shadow root before the mail's own body,
    /// under the mail's CSP, with escaped text and the light print styles.
    func testMessageDocument() throws {
        let printed: PrintedMessage = message(7, "<style>p{color:red}</style><p>Hello</p>", themed: true)
        let job: PrintJob = try XCTUnwrap(
            PrintDocument.job(subject: "Q1 <plan> & more", messages: [printed], scope: .message, dateText: dateText))
        XCTAssertEqual(job.messageIDs, [7])
        XCTAssertEqual(job.title, "Q1 <plan> & more")
        let html: String = job.html
        XCTAssertTrue(html.contains("content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid: https: http:\""))
        XCTAssertTrue(html.contains("<body class=\"rimu-text\">"))
        XCTAssertTrue(html.contains("<div class=\"p subject\">Q1 &lt;plan&gt; &amp; more</div>"))
        XCTAssertTrue(html.contains("<div class=\"label\">From</div><div class=\"value\">Anna Petrova &lt;anna@fjordworks.example&gt;</div>"))
        XCTAssertFalse(html.contains("<plan>"))
        XCTAssertEqual(html.components(separatedBy: "<template shadowrootmode=\"open\">").count - 1, 1)
        let header: Range<String.Index> = try XCTUnwrap(html.range(of: "id=\"rimu-print-header\""))
        let mail: Range<String.Index> = try XCTUnwrap(html.range(of: "<p>Hello</p>"))
        XCTAssertLessThan(header.lowerBound, mail.lowerBound)
        XCTAssertTrue(html.contains("--rimu-text-primary:#000000"))
        XCTAssertTrue(html.contains("html,body{margin:0!important}"))
        XCTAssertTrue(html.contains("print-color-adjust:exact"))
        XCTAssertFalse(html.contains("<script"))
    }

    /// A conversation: subject and count once, then per message a rule, its
    /// rows and its body in a shadow root of its own.
    func testConversationDocument() throws {
        let messages: [PrintedMessage] = [
            message(1, "<style>p{color:red}</style><p>First</p>"), message(2, "<p>Second</p>", themed: true),
            message(3, "<p>Third</p>"),
        ]
        let job: PrintJob = try XCTUnwrap(
            PrintDocument.job(subject: "Offsite", messages: messages, scope: .conversation, dateText: dateText))
        XCTAssertEqual(job.messageIDs, [1, 2, 3])
        let html: String = job.html
        XCTAssertEqual(html.components(separatedBy: "<div class=\"p subject\">Offsite</div>").count - 1, 1)
        XCTAssertTrue(html.contains("<div class=\"p count\">3 messages</div>"))
        // One root for the title, then two per message (rows, body).
        XCTAssertEqual(html.components(separatedBy: "<template shadowrootmode=\"open\">").count - 1, 7)
        XCTAssertEqual(html.components(separatedBy: "<div class=\"rule\"></div>").count - 1, 3)
        XCTAssertTrue(html.contains("<div class=\"rimu-print-body\">\n<style>p{color:red}</style><p>First</p>\n</div>"))
        XCTAssertTrue(html.contains("<div class=\"rimu-print-body rimu-text\">\n<p>Second</p>\n</div>"))
        let first: Range<String.Index> = try XCTUnwrap(html.range(of: "<p>First</p>"))
        let third: Range<String.Index> = try XCTUnwrap(html.range(of: "<p>Third</p>"))
        XCTAssertLessThan(first.lowerBound, third.lowerBound)
        XCTAssertTrue(html.contains("<body>\n"))
        XCTAssertEqual(PrintDocument.countText(1), "1 message")
    }

    /// One CSP covers a conversation: remote images load only when no message is blocked.
    func testConversationRemoteImagesNeedEveryMessageAllowed() throws {
        let allowed: [PrintedMessage] = [message(1, "a"), message(2, "b")]
        let mixed: [PrintedMessage] = [message(1, "a"), message(2, "b", remoteLoaded: false)]
        let open: String = try XCTUnwrap(PrintDocument.job(subject: "s", messages: allowed, scope: .conversation)).html
        let closed: String = try XCTUnwrap(PrintDocument.job(subject: "s", messages: mixed, scope: .conversation)).html
        XCTAssertTrue(open.contains("img-src data: rimu-cid: https: http:\""))
        XCTAssertTrue(closed.contains("img-src data: rimu-cid:\""))
        XCTAssertFalse(closed.contains("https:"))
    }

    /// A mail whose images are blocked keeps the page closed even when the core has nothing to offer for it;
    /// one that surely loads nothing does not, wherever it stands.
    func testOnlyAMailThatLoadsNothingStandsBesideLoadedImages() throws {
        func printed(_ id: UInt64, remote: RemoteLoading, selfContained: Bool) -> PrintedMessage {
            let body: RenderedBody = RenderedBody(
                document: Self.coreDocument("<p>\(id)</p>", remote: remote != .blocked), hasRemoteContent: false,
                remoteImages: 0, trackers: 0, trackerNames: [], blockedTrackers: [], remote: remote,
                sender: "anna@fjordworks.example", senderTrust: .verified, needsLightPaper: false, isHtml: true,
                isSelfContained: selfContained)
            return AppModel.printedMessage(row: FakeMailService.row(id: id, read: true), body: body, details: nil)
        }
        func page(_ messages: [PrintedMessage]) throws -> String {
            try XCTUnwrap(PrintDocument.job(subject: "s", messages: messages, scope: .conversation)).html
        }
        let loaded: PrintedMessage = printed(2, remote: .loadedOnce, selfContained: false)
        let blocked: String = try page([printed(1, remote: .blocked, selfContained: false), loaded])
        XCTAssertFalse(blocked.contains("https:"))
        let harmless: String = try page([printed(1, remote: .blocked, selfContained: true), loaded])
        XCTAssertTrue(harmless.contains("img-src data: rimu-cid: https: http:\""))
    }

    /// No messages, or a body that is not the core's, gives no job.
    func testNoJobWithoutAPrintableBody() {
        XCTAssertNil(PrintDocument.job(subject: "s", messages: [], scope: .message))
        var broken: PrintedMessage = message(1, "x")
        broken.document = "<p>loose</p>"
        XCTAssertNil(PrintDocument.job(subject: "s", messages: [broken], scope: .message))
        XCTAssertNil(PrintDocument.job(subject: "s", messages: [message(2, "y"), broken], scope: .conversation))
    }

    /// The job's title is a usable file name.
    func testJobTitle() {
        XCTAssertEqual(PrintDocument.jobTitle(subject: "Re: a/b: c\\d\n e"), "Re a b c d e")
        XCTAssertEqual(PrintDocument.jobTitle(subject: "  "), "Message")
        XCTAssertEqual(PrintDocument.jobTitle(subject: String(repeating: "x", count: 300)).count, 120)
    }

    // MARK: Commands

    /// Print… is `⌘P`, Print Conversation… `⌥⌘P`; both are File menu key equivalents and palette actions.
    func testCommandPresentation() {
        XCTAssertEqual(MailCommand.print.title, "Print…")
        XCTAssertEqual(MailCommand.printConversation.title, "Print Conversation…")
        XCTAssertEqual(MailCommand.print.shortcutLabel, "⌘P")
        XCTAssertEqual(MailCommand.printConversation.shortcutLabel, "⌥⌘P")
        XCTAssertEqual(MailCommand.print.menuShortcut, KeyboardShortcut("p", modifiers: .command))
        XCTAssertEqual(MailCommand.printConversation.menuShortcut, KeyboardShortcut("p", modifiers: [.option, .command]))
        XCTAssertEqual(MailCommand.print.menuTitle, "Print…")
        for command: MailCommand in [.print, .printConversation] {
            XCTAssertEqual(command.group, .writing)
            XCTAssertEqual(AppModel.paletteSection(of: command), .actions)
            XCTAssertTrue(AppModel.runsInMessageWindow(command))
            XCTAssertFalse(AppModel.actsThroughMailbox(command))
        }
        XCTAssertNil(KeyboardMap.command(characters: "p", hasCommandLikeModifier: true), "⌘P is the menu's, not a single key")
    }

    // MARK: Flow

    /// Records the jobs it is given.
    private final class RecordingPrinter: MailPrinting {
        /// The jobs printed, in order.
        var jobs: [PrintJob] = []
        /// What `print` answers.
        var succeeds: Bool = true

        /// Record a job.
        ///
        /// - Parameters:
        ///   - job: The job.
        ///   - loader: Unused.
        /// - Returns: `succeeds`.
        func print(_ job: PrintJob, loader: @escaping CIDSchemeHandler.Loader) async -> Bool {
            jobs.append(job)
            return succeeds
        }
    }

    /// Work's inbox with conversations 1, 2, 3 (4 and 5 belong to 3's
    /// thread), every body a core document "Body N".
    ///
    /// - Returns: The fake, the printer and the model, with nothing open.
    private func makeApp() async -> (FakeMailService, RecordingPrinter, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3, 4, 5], to: 10)
        service.setThread([3, 4, 5], threadId: 3)
        for id: UInt64 in 1...5 {
            service.setDocument(Self.coreDocument("<p>Body \(id)</p>"), for: id)
        }
        let printer: RecordingPrinter = RecordingPrinter()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, printer: printer)
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        return (service, printer, model)
    }

    /// Nothing open: Print is unavailable and does nothing.
    func testNothingOpenPrintsNothing() async {
        let (_, printer, model) = await makeApp()
        XCTAssertEqual(model.unavailableReason(.print), "Open a message first")
        XCTAssertFalse(model.canPerform(.printConversation))
        await model.perform(.print)
        XCTAssertTrue(printer.jobs.isEmpty)
    }

    /// `⌘P` prints the open message with its subject and header rows.
    func testPrintOpenMessage() async throws {
        let (service, printer, model) = await makeApp()
        await model.open(1)
        XCTAssertTrue(model.canPerform(.print))
        await model.perform(.print)
        let job: PrintJob = try XCTUnwrap(printer.jobs.first)
        XCTAssertEqual(printer.jobs.count, 1)
        XCTAssertEqual(job.messageIDs, [1])
        XCTAssertEqual(job.title, "Subject 1")
        XCTAssertTrue(job.html.contains("<div class=\"p subject\">Subject 1</div>"))
        XCTAssertTrue(job.html.contains("Sender 1 &lt;sender1@example.com&gt;"))
        XCTAssertTrue(job.html.contains("<p>Body 1</p>"))
        XCTAssertFalse(job.html.contains("class=\"p count\""))
        XCTAssertEqual(service.renderRequests.last?.id, 1)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, false)
        XCTAssertNil(model.notice)
    }

    /// In a conversation `⌘P` prints the message a reply would answer, and
    /// `⌥⌘P` every message, oldest first.
    func testPrintConversation() async throws {
        let (_, printer, model) = await makeApp()
        let row: UInt64 = try XCTUnwrap(model.list.rows.first { $0.threadId == 3 }?.id)
        await model.open(row)
        let all: [UInt64] = model.reader.state.messages.map(\.id)
        XCTAssertEqual(Set(all), [3, 4, 5])
        await model.perform(.print)
        XCTAssertEqual(printer.jobs.last?.messageIDs, [try XCTUnwrap(model.reader.replyTargetID)])
        await model.perform(.printConversation)
        let job: PrintJob = try XCTUnwrap(printer.jobs.last)
        XCTAssertEqual(job.messageIDs, all)
        XCTAssertTrue(job.html.contains("<div class=\"p count\">3 messages</div>"))
        for id: UInt64 in all {
            XCTAssertTrue(job.html.contains("<p>Body \(id)</p>"))
        }
    }

    /// Remote images print only for a message they were loaded for on screen.
    func testPrintKeepsRemoteChoice() async throws {
        let (service, printer, model) = await makeApp()
        service.setRemote(images: 2, trackers: 0, sender: "sender1@example.com", for: 1)
        await model.open(1)
        await model.perform(.print)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, false)
        try await model.reader.perform(.loadOnce, on: 1)
        await model.perform(.print)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, true)
        XCTAssertEqual(printer.jobs.count, 2)
    }

    /// Several selected conversations are not printed.
    func testSelectionIsNotPrinted() async {
        let (_, printer, model) = await makeApp()
        await model.open(1)
        await model.toggleSelection(1)
        await model.toggleSelection(2)
        XCTAssertEqual(model.unavailableReason(.print), "Not for several conversations")
        await model.perform(.print)
        await model.perform(.printConversation)
        XCTAssertTrue(printer.jobs.isEmpty)
    }

    /// The right-click menu's Print… prints the clicked row without opening it.
    func testRowMenuPrintsTheClickedRow() async throws {
        let (_, printer, model) = await makeApp()
        await model.open(1)
        model.openRowMenu(.conversation(2), at: CGPoint(x: 10, y: 10))
        XCTAssertTrue(model.rowMenu?.entries.contains(.item(.print, enabled: true)) ?? false)
        await model.chooseRowMenu(.print)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(printer.jobs.last?.messageIDs, [2])
        XCTAssertEqual(printer.jobs.last?.title, "Subject 2")
        XCTAssertEqual(model.reader.state.row?.id, 1, "the open conversation stays")
        model.openRowMenu(.conversation(1), at: CGPoint(x: 10, y: 10))
        await model.chooseRowMenu(.print)
        XCTAssertEqual(printer.jobs.last?.messageIDs, [1])
    }

    /// A body that cannot be rendered, or a printer that fails, shows "Could not print".
    func testFailuresAreShown() async {
        let (service, printer, model) = await makeApp()
        await model.open(1)
        service.setDocument("<p>not a core document</p>", for: 1)
        await model.perform(.print)
        XCTAssertEqual(model.notice, "Could not print: the message could not be laid out")
        XCTAssertTrue(printer.jobs.isEmpty)
        service.setDocument(Self.coreDocument("<p>ok</p>"), for: 1)
        printer.succeeds = false
        await model.perform(.print)
        XCTAssertEqual(model.notice, "Could not print: the page could not be prepared")
    }

    // MARK: A real print

    /// WebKit prints a conversation into a paged PDF, with no dialog and no
    /// JavaScript: the app's rows keep their own look whatever the mail's
    /// styles say, every body is there, and a long mail runs over pages.
    func testPrintsAConversationIntoAPDF() async throws {
        let long: String = (0..<70).map { "<p>Paragraph \($0) of the long mail, with enough words to fill a line.</p>" }.joined()
        let messages: [PrintedMessage] = [
            message(1, "<style>div,p{color:red;font-size:40px}</style><p>FIRSTBODY</p>\(long)"),
            message(2, "<p>SECONDBODY</p>", themed: true),
        ]
        let job: PrintJob = try XCTUnwrap(PrintDocument.job(subject: "Printed subject", messages: messages, scope: .conversation))
        let url: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let printer: WebMessagePrinter = WebMessagePrinter(destination: .file(url))
        let printed: Bool = await printer.print(job, loader: { _, _ in nil })
        XCTAssertTrue(printed)
        let document: PDFDocument = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertGreaterThan(document.pageCount, 2, "70 paragraphs at 40 px do not fit two pages")
        let text: String = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
        for needle: String in ["Printed subject", "2 messages", "From", "Anna Petrova <anna@fjordworks.example>", "FIRSTBODY", "SECONDBODY", "Paragraph 69"] {
            XCTAssertTrue(text.contains(needle), needle)
        }
        // The subject is 17 pt, not the mail's 40 px: the mail's styles stay in its own root.
        let first: PDFPage = try XCTUnwrap(document.page(at: 0))
        let subject: PDFSelection = try XCTUnwrap(document.findString("Printed subject", withOptions: []).first)
        XCTAssertLessThan(subject.bounds(for: first).height, 30)
        let body: PDFSelection = try XCTUnwrap(document.findString("FIRSTBODY", withOptions: []).first)
        XCTAssertGreaterThan(body.bounds(for: first).height, 35)
        // 54 pt margins: nothing is printed left of them.
        XCTAssertGreaterThanOrEqual(subject.bounds(for: first).minX, WebMessagePrinter.margin - 1)
    }
}
