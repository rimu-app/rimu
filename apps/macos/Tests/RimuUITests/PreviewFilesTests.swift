import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The copies of attachments written for Quick Look: gone once Quick Look is
/// done with them, while those written for Open stay.
@MainActor
final class PreviewFilesTests: XCTestCase {
    /// The session's folder; removed after each test.
    private var base: URL = FileManager.default.temporaryDirectory

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-preview-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: base)
    }

    /// A model with two attachments on message 1, whose copies go without delay.
    ///
    /// - Parameters:
    ///   - handedOn: Whether another app may have been given a previewed file.
    ///   - opened: Collects files handed to "open".
    /// - Returns: The fake core and the model.
    private func makeModel(
        handedOn: Bool = false, opened: LockedBox<[URL]> = LockedBox([])
    ) -> (service: FakeMailService, model: AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setAttachments(
            ["a.txt", "b.txt"].map { AttachmentFile(filename: $0, mime: "text/plain", data: Data($0.utf8)) }, for: 1)
        let session: AttachmentSession = AttachmentSession(base: base)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            attachmentSession: session,
            openFile: { url in opened.update { $0.append(url) } })
        model.previewFiles = PreviewFiles(session: session, delay: .zero, mayBeHandedOn: { _ in handedOn })
        return (service, model)
    }

    /// Wait for every removal that was begun.
    ///
    /// - Parameter model: The model.
    private func removals(of model: AppModel) async {
        for removal in model.previewFiles.removals.values {
            await removal.value
        }
    }

    /// The names of the files in the session's folder.
    private var names: [String] {
        let found: [URL] = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return found.map(\.lastPathComponent).filter { $0.hasSuffix(".txt") }.sorted()
    }

    /// Closing Quick Look removes the copy, and closing it again changes nothing.
    func testClosingRemovesTheCopy() async throws {
        let model: AppModel = makeModel().model
        let shown: URL? = await model.perform(.preview, messageID: 1, index: 0)
        XCTAssertEqual(model.quickLookURL, shown)
        XCTAssertEqual(names, ["a.txt"])
        model.closeQuickLook()
        XCTAssertNil(model.quickLookURL)
        model.closeQuickLook()
        await removals(of: model)
        XCTAssertEqual(names, [])
    }

    /// Another preview removes the copy of the one before and keeps its own.
    func testAnotherPreviewRemovesTheOneBefore() async throws {
        let model: AppModel = makeModel().model
        await model.perform(.preview, messageID: 1, index: 0)
        let second: URL? = await model.perform(.preview, messageID: 1, index: 1)
        await removals(of: model)
        XCTAssertEqual(model.quickLookURL, second)
        XCTAssertEqual(names, ["b.txt"])
    }

    /// The copy is still there while the panel fades out.
    func testTheCopyOutlivesThePanelForAMoment() async throws {
        let model: AppModel = makeModel().model
        model.previewFiles = PreviewFiles(session: model.attachmentSession, delay: .milliseconds(200), mayBeHandedOn: { _ in false })
        await model.perform(.preview, messageID: 1, index: 0)
        model.closeQuickLook()
        XCTAssertEqual(names, ["a.txt"])
        await removals(of: model)
        XCTAssertEqual(names, [])
    }

    /// A file that was both previewed and opened stays for the app that has it.
    func testAnOpenedFileStays() async throws {
        let opened: LockedBox<[URL]> = LockedBox([])
        let model: AppModel = makeModel(opened: opened).model
        let shown: URL? = await model.perform(.preview, messageID: 1, index: 0)
        let handed: URL? = await model.perform(.open, messageID: 1, index: 0)
        XCTAssertNotEqual(shown, handed)
        XCTAssertEqual(model.quickLookURL, shown, "opening leaves the preview as it is")
        model.closeQuickLook()
        await removals(of: model)
        XCTAssertEqual(opened.value, [handed])
        XCTAssertEqual(names, ["a.txt"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(handed)), Data("a.txt".utf8))
    }

    /// A copy that Quick Look may have opened in another app stays.
    func testACopyHandedOnByQuickLookStays() async throws {
        let model: AppModel = makeModel(handedOn: true).model
        await model.perform(.preview, messageID: 1, index: 0)
        model.closeQuickLook()
        await removals(of: model)
        XCTAssertEqual(names, ["a.txt"])
    }

    /// With no window open nothing shows a preview, so no copy of it is
    /// written; Open still works, and a preview does once the window is back.
    func testNoCopyIsWrittenThatNothingShows() async throws {
        let model: AppModel = makeModel().model
        model.leaveQuestions(of: model.mainWindow)
        let unseen: URL? = await model.perform(.preview, messageID: 1, index: 0)
        XCTAssertNil(unseen)
        XCTAssertNil(model.quickLookURL)
        XCTAssertEqual(names, [])
        await model.perform(.open, messageID: 1, index: 1)
        XCTAssertEqual(names, ["b.txt"])
        model.mainWindowOpened()
        await model.perform(.preview, messageID: 1, index: 0)
        XCTAssertEqual(names, ["a.txt", "b.txt"])
    }

    /// Open a message window of message 1 and give it the keyboard.
    ///
    /// - Parameter model: The model.
    /// - Returns: The window.
    private func openWindow(_ model: AppModel) throws -> MailTab {
        let window: MailTab = MailTab(row: try XCTUnwrap((model.service as? FakeMailService)?.message(1)), service: model.service)
        model.messageWindows.open(window)
        model.messageWindows.focus(window.id)
        return window
    }

    /// With the main window closed Quick Look is shown over the message
    /// window it was asked for in, and goes with that one only.
    func testAMessageWindowShowsQuickLookWithoutTheMainWindow() async throws {
        let model: AppModel = makeModel().model
        let window: MailTab = try openWindow(model)
        let other: MailTab = try openWindow(model)
        model.messageWindows.focus(window.id)
        model.leaveQuestions(of: model.mainWindow)
        model.quickLookWindowClosed(.main)
        let shown: URL? = await model.perform(.preview, messageID: 1, index: 0)
        XCTAssertNotNil(shown)
        XCTAssertEqual(model.quickLookFile(over: .message(window.id)), shown)
        XCTAssertNil(model.quickLookFile(over: .message(other.id)))

        // It stays where it is when the main window is back or another window closes.
        model.mainWindowOpened()
        XCTAssertFalse(model.quickLookWindowClosed(.message(other.id)))
        let second: URL? = await model.perform(.preview, messageID: 1, index: 1)
        XCTAssertEqual(model.quickLookFile(over: .message(window.id)), second)
        XCTAssertNil(model.quickLookFile(over: .main))
        XCTAssertTrue(model.quickLookWindowClosed(.message(window.id)))
        await removals(of: model)
        XCTAssertNil(model.quickLookURL)
        XCTAssertEqual(names, [])
    }

    /// With the main window open that one shows it, as for its own mail.
    func testTheMainWindowShowsQuickLookForAMessageWindow() async throws {
        let model: AppModel = makeModel().model
        let window: MailTab = try openWindow(model)
        let shown: URL? = await model.perform(.preview, messageID: 1, index: 0)
        XCTAssertNotNil(shown)
        XCTAssertEqual(model.quickLookFile(over: .main), shown)
        XCTAssertFalse(model.quickLookWindowClosed(.message(window.id)))
        XCTAssertEqual(model.quickLookURL, shown)
        XCTAssertTrue(model.quickLookWindowClosed(.main))
        XCTAssertNil(model.quickLookURL)
    }

    /// A preview still being read when the window it was asked for in closes
    /// is not shown over another one; one asked for elsewhere is.
    func testAPreviewGoesWithItsWindow() async throws {
        for closesItsOwn in [true, false] {
            let (service, model): (FakeMailService, AppModel) = makeModel()
            let window: MailTab = try openWindow(model)
            let gate: DispatchSemaphore = DispatchSemaphore(value: 0)
            let isHeld: LockedBox<Bool> = LockedBox(false)
            service.attachmentHook = {
                isHeld.update { $0 = true }
                gate.wait()
            }
            let late: Task<URL?, Never> = Task { await model.perform(.preview, messageID: 1, index: 0) }
            while !isHeld.value {
                try await Task.sleep(for: .milliseconds(5))
            }
            service.attachmentHook = nil
            if closesItsOwn {
                model.quickLookWindowClosed(.message(window.id))
            } else {
                model.leaveQuestions(of: model.mainWindow)
                model.quickLookWindowClosed(.main)
            }
            gate.signal()
            let shown: URL? = await late.value
            XCTAssertEqual(shown == nil, closesItsOwn)
            XCTAssertEqual(model.quickLookFile(over: .message(window.id)), shown)
            XCTAssertEqual(names, closesItsOwn ? [] : ["a.txt"])
            model.closeQuickLook()
            await removals(of: model)
        }
    }

    /// A preview still being read when Quick Look is closed, or when another
    /// one is asked for, is not shown and leaves nothing; an Open is not affected.
    func testAPreviewNoLongerWantedLeavesNothing() async throws {
        for closes in [true, false] {
            let (service, model): (FakeMailService, AppModel) = makeModel()
            await model.perform(.preview, messageID: 1, index: 0)
            let gate: DispatchSemaphore = DispatchSemaphore(value: 0)
            let held: LockedBox<Int> = LockedBox(0)
            service.attachmentHook = {
                held.update { $0 += 1 }
                gate.wait()
            }
            let late: Task<URL?, Never> = Task { await model.perform(.preview, messageID: 1, index: 0) }
            let open: Task<URL?, Never> = Task { await model.perform(.open, messageID: 1, index: 0) }
            while held.value < 2 {
                try await Task.sleep(for: .milliseconds(5))
            }
            service.attachmentHook = nil
            if closes {
                model.closeQuickLook()
            } else {
                await model.perform(.preview, messageID: 1, index: 1)
            }
            gate.signal()
            gate.signal()
            let shown: URL? = await late.value
            XCTAssertNil(shown)
            let handed: URL? = await open.value
            XCTAssertNotNil(handed)
            await removals(of: model)
            XCTAssertEqual(model.quickLookURL?.lastPathComponent, closes ? nil : "b.txt")
            XCTAssertEqual(names, closes ? ["a.txt"] : ["a.txt", "b.txt"], "the opened one, and what is shown")
            try FileManager.default.removeItem(at: base)
        }
    }
}
