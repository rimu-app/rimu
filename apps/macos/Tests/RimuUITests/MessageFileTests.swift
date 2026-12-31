import AppKit
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Opening an .eml file: a message window over the file's message, which is
/// in no mailbox; what works there and what does not; files that are not
/// messages; and the app delegate keeping files until the app is ready.
@MainActor
final class MessageFileTests: XCTestCase {
    /// A scratch folder of this test, removed afterwards.
    private var folder: URL = FileManager.default.temporaryDirectory

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-file-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Write a file in the scratch folder.
    ///
    /// - Parameters:
    ///   - name: The file's name.
    ///   - text: Its content.
    /// - Returns: The file.
    private func file(_ name: String, _ text: String) throws -> URL {
        let url: URL = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// One account with messages 1 and 2 in its inbox, nothing open.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2], to: 10)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        return (service, model)
    }

    /// A file opens in a message window of its own, read off the main
    /// thread, with the caption naming the file; the mailbox list is untouched.
    func testAFileOpensInAMessageWindow() async throws {
        let (service, model) = await makeApp()
        let url: URL = try file("Quarterly report.eml", "From: a@example.com\r\nSubject: Report\r\n\r\nHello\r\n")
        let before: [UInt64] = model.list.rows.map(\.id)
        await model.openMessageFile(url)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        XCTAssertEqual(model.messageWindows.takePendingOpen(), [window.id])
        let row: MessageRow = try XCTUnwrap(window.reader.state.row)
        XCTAssertEqual(row.subject, "Report")
        XCTAssertNil(row.mailboxId)
        XCTAssertTrue(model.isMessageFile(row))
        XCTAssertFalse(model.isMessageFile(FakeMailService.row(id: 1, read: true)))
        XCTAssertEqual(model.messageFileNames[row.id], "Quarterly report.eml")
        XCTAssertEqual(
            AppModel.messageFileCaption(fileName: "Quarterly report.eml"),
            "Opened from the file “Quarterly report.eml” · Not in a mailbox")
        XCTAssertEqual(window.reader.state.messages.map(\.id), [row.id])
        XCTAssertEqual(service.renderRequests.last?.id, row.id)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, false)
        XCTAssertEqual(model.list.rows.map(\.id), before)
        XCTAssertNil(model.notice)
        XCTAssertEqual(service.messageSource.calls, ["openMessageFile"])
        XCTAssertEqual(service.messageSource.mainThreadCalls, 0)
    }

    /// The same file again brings its window forward; another file gets another window.
    func testTheSameFileReusesItsWindow() async throws {
        let (service, model) = await makeApp()
        let url: URL = try file("a.eml", "Subject: A\r\n\r\nA\r\n")
        await model.openMessageFile(url)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        _ = model.messageWindows.takePendingOpen()
        await model.openMessageFile(folder.appendingPathComponent("./a.eml"))
        XCTAssertEqual(model.messageWindows.windows.count, 1)
        XCTAssertEqual(model.messageWindows.takePendingOpen(), [window.id])
        XCTAssertEqual(service.messageSource.calls, ["openMessageFile"])
        await model.openMessageFile(try file("b.eml", "Subject: B\r\n\r\nB\r\n"))
        XCTAssertEqual(model.messageWindows.windows.count, 2)
    }

    /// A file that is not a message, or is missing, opens nothing and says so.
    func testAFileThatIsNotAMessageIsRefused() async throws {
        let (_, model) = await makeApp()
        await model.openMessageFile(try file("notes.eml", "just some text without any header\n"))
        XCTAssertEqual(model.notice, "Could not open the file: it is not an email message.")
        XCTAssertTrue(model.messageWindows.windows.isEmpty)
        model.notice = nil
        await model.openMessageFile(folder.appendingPathComponent("missing.eml"))
        XCTAssertEqual(model.notice, "Could not open the file: it is not an email message.")
        XCTAssertTrue(model.messageFileNames.isEmpty)
    }

    /// In a file's window the commands that need a mailbox copy are
    /// unavailable and do nothing; reading, answering, printing and the
    /// source commands are available.
    func testCommandsInAFileWindow() async throws {
        let (service, model) = await makeApp()
        await model.openMessageFile(try file("a.eml", "From: a@example.com\r\nSubject: A\r\n\r\nA\r\n"))
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        model.messageWindows.focus(window.id)
        let callsBefore: [String] = service.calls
        let refused: [MailCommand] = [
            .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead, .move, .label,
        ]
        for command in refused {
            XCTAssertEqual(model.unavailableReason(command), AppModel.noMailboxForActions, "\(command)")
            XCTAssertFalse(AppModel.runsOnMessageFile(command))
            await model.perform(command)
        }
        XCTAssertEqual(service.calls, callsBefore, "nothing reached the core")
        XCTAssertEqual(model.messageWindows.windows.count, 1, "the window stays")
        for command: MailCommand in [
            .reply, .replyAll, .forward, .print, .copyMessageMarkdown, .copyConversationMarkdown, .saveMessage, .showHeaders,
            .showRawMessage,
        ] {
            XCTAssertTrue(AppModel.runsOnMessageFile(command))
            XCTAssertNotEqual(model.unavailableReason(command), AppModel.noMailboxForActions, "\(command)")
        }
        XCTAssertNil(model.unavailableReason(.showHeaders))
        XCTAssertNil(model.unavailableReason(.saveMessage))

        await model.perform(.showRawMessage)
        let row: MessageRow = try XCTUnwrap(window.reader.state.row)
        XCTAssertEqual(model.sources.windows.map(\.messageID), [row.id])
        XCTAssertEqual(
            model.sources.windows.first?.copyText, "From: a@example.com\nSubject: A\n\nA\n",
            "the file's own text, with the line ends the window shows")

        model.messageWindows.blur(window.id)
        XCTAssertNotEqual(model.unavailableReason(.archive), AppModel.noMailboxForActions, "only in the file's window")
    }

    /// Every command is either allowed on a file's message or refused there.
    func testEveryCommandIsDecidedForFiles() {
        let refused: Set<MailCommand> = [
            .archive, .trash, .spam, .snooze, .toggleStar, .markUnread, .markRead, .toggleRead, .move, .label,
        ]
        for command in MailCommand.allCases {
            XCTAssertEqual(AppModel.runsOnMessageFile(command), !refused.contains(command), "\(command)")
            XCTAssertEqual(
                AppModel.actsOnSourceWindow(command), [.saveMessage, .showHeaders, .showRawMessage].contains(command),
                "\(command)")
        }
    }

    // MARK: The app delegate

    /// The app delegate keeps files until the app is ready, then hands them over in order.
    func testTheAppDelegateKeepsFilesUntilTheAppIsReady() {
        let before: (@MainActor (URL) -> Void)? = RimuAppDelegate.openMessageFile
        defer { RimuAppDelegate.openMessageFile = before }
        RimuAppDelegate.openMessageFile = nil
        let first: URL = folder.appendingPathComponent("1.eml")
        let second: URL = folder.appendingPathComponent("2.eml")
        XCTAssertTrue(RimuAppDelegate.open(first))
        XCTAssertTrue(RimuAppDelegate.open(second))
        var opened: [URL] = []
        RimuAppDelegate.openMessageFile = { opened.append($0) }
        XCTAssertEqual(opened, [first, second])
        RimuAppDelegate.open(first)
        XCTAssertEqual(opened.count, 3, "handed over at once when the app is ready")
        RimuAppDelegate.openMessageFile = nil
        RimuAppDelegate.openMessageFile = { opened.append($0) }
        XCTAssertEqual(opened.count, 3, "each file once")
    }

    /// An "open documents" event names one file or a list of files.
    func testTheFilesOfAnOpenDocumentsEvent() {
        let first: URL = folder.appendingPathComponent("1.eml")
        let second: URL = folder.appendingPathComponent("2.eml")
        let one: NSAppleEventDescriptor = NSAppleEventDescriptor(fileURL: first)
        XCTAssertEqual(RimuAppDelegate.fileURLs(in: one).map(\.path), [first.path])
        let list: NSAppleEventDescriptor = NSAppleEventDescriptor.list()
        list.insert(NSAppleEventDescriptor(fileURL: first), at: 1)
        list.insert(NSAppleEventDescriptor(fileURL: second), at: 2)
        XCTAssertEqual(RimuAppDelegate.fileURLs(in: list).map(\.path), [first.path, second.path])
        XCTAssertEqual(RimuAppDelegate.fileURLs(in: NSAppleEventDescriptor.list()), [])
    }

    /// The bundle declares .eml as a document it can view, without claiming to be the default.
    func testTheBundleDeclaresMessageFiles() throws {
        let plist: URL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Packaging/Info.plist")
        let info: [String: Any] = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        let types: [[String: Any]] = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let mail: [String: Any] = try XCTUnwrap(types.first)
        XCTAssertEqual(mail["CFBundleTypeRole"] as? String, "Viewer")
        XCTAssertEqual(mail["LSHandlerRank"] as? String, "Alternate")
        XCTAssertEqual(
            Set(try XCTUnwrap(mail["LSItemContentTypes"] as? [String])), ["com.apple.mail.email", "public.email-message"])
    }
}
