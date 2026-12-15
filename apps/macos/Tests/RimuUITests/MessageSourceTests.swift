import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Save Message…, Show Headers and Show Raw Message: their titles, keys and
/// places, which message they take, when they are unavailable, the file a
/// save writes, and the source window's model and center.
@MainActor
final class MessageSourceTests: XCTestCase {
    /// A save panel that answers with a set destination and records the names offered.
    @MainActor
    private final class RecordingSavePanel: MessageSavePanel {
        /// The names offered, in order.
        private(set) var names: [String] = []
        /// Where the next save goes; `nil` cancels.
        var answer: URL?

        /// Record the name and answer.
        ///
        /// - Parameter suggestedName: The file name offered.
        /// - Returns: `answer`.
        func destination(suggestedName: String) async -> URL? {
            names.append(suggestedName)
            return answer
        }
    }

    /// A scratch folder of this test, removed afterwards.
    private var folder: URL = FileManager.default.temporaryDirectory

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-source-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Work's inbox with conversations 1, 2, 3 (4 and 5 belong to 3's thread).
    ///
    /// - Returns: The fake, the save panel and the model, with nothing open.
    private func makeApp() async -> (FakeMailService, RecordingSavePanel, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3, 4, 5], to: 10)
        service.setThread([3, 4, 5], threadId: 3)
        let panel: RecordingSavePanel = RecordingSavePanel()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            attachmentSession: AttachmentSession(base: folder.appendingPathComponent("session")),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, savePanel: panel)
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        return (service, panel, model)
    }

    // MARK: The commands

    /// The titles, and the same keys in every preset, in the menu bar and on the row menu.
    func testTitlesAndKeysInEveryPreset() {
        XCTAssertEqual(MailCommand.saveMessage.title, "Save Message…")
        XCTAssertEqual(MailCommand.showHeaders.title, "Show Headers")
        XCTAssertEqual(MailCommand.showRawMessage.title, "Show Raw Message")
        let expected: [(MailCommand, RowMenuItem, String, KeyChord)] = [
            (.saveMessage, .saveMessage, "⇧⌘S", KeyChord(key: "s", modifiers: [.command, .shift])),
            (.showHeaders, .showHeaders, "⇧⌘H", KeyChord(key: "h", modifiers: [.command, .shift])),
            (.showRawMessage, .showRawMessage, "⌥⌘U", KeyChord(key: "u", modifiers: [.command, .option])),
        ]
        for preset in KeymapPreset.allCases {
            for (command, item, label, chord) in expected {
                XCTAssertEqual(Keymap.chords(for: command, in: preset), [chord], "\(preset) \(command)")
                XCTAssertEqual(Keymap.command(for: chord, in: preset), command, "\(preset) \(command)")
                XCTAssertEqual(item.key(in: preset), label, "\(preset) \(command)")
                XCTAssertEqual(item.title, command.title)
            }
        }
    }

    /// The three commands are palette actions, with their keys shown there.
    func testThePaletteHasTheCommands() {
        for command: MailCommand in [.saveMessage, .showHeaders, .showRawMessage] {
            XCTAssertEqual(AppModel.paletteSection(of: command), .actions, "\(command)")
        }
    }

    /// The shortcuts table has a row for saving and one for the two views.
    func testTheShortcutsTableHasTheRows() {
        for preset in KeymapPreset.allCases {
            let rows: [ShortcutRow] = ShortcutTable.groups(for: preset).flatMap(\.rows)
            XCTAssertEqual(rows.first { $0.label == "Save message" }?.keys, ["⇧⌘S"], "\(preset)")
            XCTAssertEqual(rows.first { $0.label == "Show headers / raw message" }?.keys, ["⇧⌘H", "⌥⌘U"], "\(preset)")
        }
    }

    // MARK: Availability

    /// Nothing open, or several conversations selected: the commands are
    /// unavailable for Print's reasons and do nothing.
    func testUnavailableWithNothingOpenAndWithSeveralSelected() async {
        let (service, panel, model) = await makeApp()
        panel.answer = folder.appendingPathComponent("never.eml")
        for command: MailCommand in [.saveMessage, .showHeaders, .showRawMessage] {
            XCTAssertEqual(model.unavailableReason(command), "Open a message first", "\(command)")
            await model.perform(command)
        }
        await model.open(1)
        await model.toggleSelection(1)
        await model.toggleSelection(2)
        for command: MailCommand in [.saveMessage, .showHeaders, .showRawMessage] {
            XCTAssertEqual(model.unavailableReason(command), "Not for several conversations", "\(command)")
            await model.perform(command)
        }
        XCTAssertTrue(panel.names.isEmpty)
        XCTAssertTrue(model.sources.windows.isEmpty)
        XCTAssertTrue(service.messageSource.calls.isEmpty)
    }

    /// With several rows selected the right-click menu has none of the three items.
    func testTheSelectionMenuHasNoSourceItems() async throws {
        let (_, _, model) = await makeApp()
        await model.toggleSelection(1)
        await model.toggleSelection(2)
        model.openRowMenu(.conversation(1), at: .zero)
        let entries: [RowMenuEntry] = try XCTUnwrap(model.rowMenu).entries
        for item: RowMenuItem in [.print, .saveMessage, .showHeaders, .showRawMessage] {
            XCTAssertFalse(entries.contains(.item(item, enabled: true)), "\(item)")
            XCTAssertFalse(entries.contains(.item(item, enabled: false)), "\(item)")
        }
    }

    // MARK: Save Message…

    /// `⇧⌘S` offers the subject as the file's name and writes the raw bytes unchanged.
    func testSaveWritesTheRawBytesUnchanged() async throws {
        let (service, panel, model) = await makeApp()
        let raw: Data = Data([0x46, 0x72, 0x6F, 0x6D, 0x3A, 0x20, 0xFF, 0xFE, 0x0D, 0x0A, 0x0D, 0x0A, 0x00, 0x80])
        service.messageSource.setRaw(raw, for: 1)
        let destination: URL = folder.appendingPathComponent("Subject 1.eml")
        panel.answer = destination
        await model.open(1)
        XCTAssertTrue(model.canPerform(.saveMessage))
        await model.perform(.saveMessage)
        XCTAssertEqual(panel.names, ["Subject 1.eml"])
        XCTAssertEqual(try Data(contentsOf: destination), raw)
        XCTAssertTrue(SystemQuarantine().isMarked(destination), "marked as downloaded, like a saved attachment")
        XCTAssertNil(model.notice)
        XCTAssertEqual(service.messageSource.mainThreadCalls, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["Subject 1.eml"])
    }

    /// Saving over a file replaces it; cancelling the panel writes nothing.
    func testSaveReplacesAndCancelWritesNothing() async throws {
        let (service, panel, model) = await makeApp()
        let destination: URL = folder.appendingPathComponent("kept.eml")
        try Data("old".utf8).write(to: destination)
        await model.open(2)
        await model.perform(.saveMessage)
        XCTAssertEqual(try Data(contentsOf: destination), Data("old".utf8), "cancelled")
        XCTAssertTrue(service.messageSource.calls.isEmpty)
        panel.answer = destination
        await model.perform(.saveMessage)
        XCTAssertEqual(try Data(contentsOf: destination), FakeMailService.sampleRaw(2))
    }

    /// In a conversation the message a reply would answer is saved, as Print… takes it.
    func testSaveTakesTheMessageAReplyWouldAnswer() async throws {
        let (service, panel, model) = await makeApp()
        panel.answer = folder.appendingPathComponent("thread.eml")
        let row: UInt64 = try XCTUnwrap(model.list.rows.first { $0.threadId == 3 }?.id)
        await model.open(row)
        let target: UInt64 = try XCTUnwrap(model.reader.replyTargetID)
        await model.perform(.saveMessage)
        XCTAssertEqual(service.messageSource.calls, ["rawMessage \(target)"])
    }

    /// A message that cannot be read, or a folder that cannot be written, is reported.
    func testSaveFailuresAreShown() async throws {
        let (service, _, model) = await makeApp()
        service.messageSource.setFailure(RimuError.NotFound(message: "the message is gone"))
        let saved: Bool = await model.saveMessage(id: 1, to: folder.appendingPathComponent("a.eml"))
        XCTAssertFalse(saved)
        XCTAssertTrue(try XCTUnwrap(model.notice).hasPrefix("Could not save the message: "))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        service.messageSource.setFailure(nil)
        model.notice = nil
        let missing: URL = folder.appendingPathComponent("no such folder/a.eml")
        let savedThere: Bool = await model.saveMessage(id: 1, to: missing)
        XCTAssertFalse(savedThere)
        XCTAssertTrue(try XCTUnwrap(model.notice).hasPrefix("Could not save the message: "))
    }

    /// The right-click menu's Save Message… saves the clicked row without opening it.
    func testRowMenuSavesTheClickedRow() async throws {
        let (service, panel, model) = await makeApp()
        panel.answer = folder.appendingPathComponent("row.eml")
        await model.open(1)
        model.openRowMenu(.conversation(2), at: .zero)
        XCTAssertTrue(model.rowMenu?.entries.contains(.item(.saveMessage, enabled: true)) ?? false)
        await model.chooseRowMenu(.saveMessage)
        XCTAssertNil(model.rowMenu)
        XCTAssertEqual(panel.names, ["Subject 2.eml"])
        XCTAssertEqual(service.messageSource.calls, ["rawMessage 2"])
        XCTAssertEqual(model.reader.state.row?.id, 1, "the open conversation stays")
    }

    // MARK: The source window

    /// `⇧⌘H` opens the message's source window on Headers; `⌥⌘U` for the
    /// same message switches that window and asks for it again.
    func testShowHeadersThenRawUsesOneWindow() async throws {
        let (service, _, model) = await makeApp()
        service.messageSource.setHeaders(
            [SourceHeader(name: "From", value: "a@example.com"), SourceHeader(name: "Subject", value: "Hi")], for: 1)
        await model.open(1)
        await model.perform(.showHeaders)
        let window: MessageSourceModel = try XCTUnwrap(model.sources.windows.first)
        XCTAssertEqual(model.sources.takePendingOpen(), [window.id])
        XCTAssertEqual(window.messageID, 1)
        XCTAssertEqual(window.title, "Subject 1")
        XCTAssertEqual(window.view, .headers)
        XCTAssertEqual(window.caption, "2 headers, in the order they arrived")
        XCTAssertEqual(window.copyText, "From: a@example.com\nSubject: Hi")
        XCTAssertNil(window.cutNotice)
        XCTAssertEqual(service.messageSource.mainThreadCalls, 0)

        await model.perform(.showRawMessage)
        XCTAssertEqual(model.sources.windows.count, 1)
        XCTAssertEqual(model.sources.takePendingOpen(), [window.id], "brought forward")
        XCTAssertEqual(window.view, .raw)
        XCTAssertEqual(window.copyText, "From: Sender 1 <sender1@example.com>\nSubject: Subject 1\n\nBody 1\n")
        XCTAssertTrue(window.caption.hasPrefix("The message as it was delivered · "))
        XCTAssertEqual(service.messageSource.calls, ["messageHeaders 1", "rawMessage 1"], "read once")
    }

    /// The right-click menu's items open the clicked row's source, and a child row's own message.
    func testRowMenuShowsTheClickedRow() async throws {
        let (_, _, model) = await makeApp()
        await model.open(1)
        model.openRowMenu(.conversation(2), at: .zero)
        await model.chooseRowMenu(.showRawMessage)
        XCTAssertEqual(model.sources.windows.map(\.messageID), [2])
        XCTAssertEqual(model.sources.windows.first?.view, .raw)
        let row: UInt64 = try XCTUnwrap(model.list.rows.first { $0.threadId == 3 }?.id)
        await model.list.expand(row)
        let child: UInt64 = try XCTUnwrap(model.list.children(of: row).last?.id)
        model.openRowMenu(.child(row: row, message: child), at: .zero)
        XCTAssertTrue(model.rowMenu?.entries.contains(.item(.showHeaders, enabled: true)) ?? false)
        await model.chooseRowMenu(.showHeaders)
        XCTAssertEqual(model.sources.windows.map(\.messageID), [2, child])
        XCTAssertEqual(model.sources.windows.last?.view, .headers)
    }

    /// While a source window has the keyboard the commands are about it:
    /// the views switch in place and Save… saves its message.
    func testTheSourceWindowWithTheKeyboardTakesTheCommands() async throws {
        let (service, panel, model) = await makeApp()
        await model.open(1)
        await model.perform(.showHeaders)
        let window: MessageSourceModel = try XCTUnwrap(model.sources.windows.first)
        _ = model.sources.takePendingOpen()
        model.sources.focus(window.id)
        await model.open(2)
        await model.toggleSelection(1)
        await model.toggleSelection(2)
        XCTAssertNil(model.unavailableReason(.showRawMessage), "the selection in the main window does not matter")
        await model.perform(.showRawMessage)
        XCTAssertEqual(window.view, .raw)
        XCTAssertEqual(model.sources.windows.count, 1)
        XCTAssertTrue(model.sources.pendingOpen.isEmpty)
        panel.answer = folder.appendingPathComponent("from-window.eml")
        await model.perform(.saveMessage)
        XCTAssertEqual(panel.names, ["Subject 1.eml"])
        XCTAssertEqual(service.messageSource.calls.last, "rawMessage 1")
        model.sources.blur(window.id)
        XCTAssertEqual(model.unavailableReason(.showRawMessage), "Not for several conversations")
    }

    /// A raw message over a megabyte shows its first megabyte and says so; Copy copies what is shown.
    func testALargeMessageIsCut() async throws {
        let (service, _, model) = await makeApp()
        var raw: Data = Data("Subject: Big\r\n\r\n".utf8)
        raw.append(Data(repeating: 0x61, count: 3 * 1_048_576))
        service.messageSource.setRaw(raw, for: 1)
        await model.open(1)
        await model.perform(.showRawMessage)
        let window: MessageSourceModel = try XCTUnwrap(model.sources.windows.first)
        let notice: String = try XCTUnwrap(window.cutNotice)
        XCTAssertTrue(notice.hasPrefix("Showing the first 1 MB of "), notice)
        XCTAssertTrue(notice.hasSuffix(". Save the message to see all of it."), notice)
        // The first megabyte, less the two carriage returns the shown text drops.
        XCTAssertEqual(window.copyText?.utf8.count, 1_048_576 - 2)
        window.view = .headers
        XCTAssertNil(window.cutNotice)
        XCTAssertEqual(window.caption, "1 header")
    }

    /// A message that cannot be read leaves the window saying why, with nothing to copy.
    func testAFailedReadIsShown() async throws {
        let (service, _, model) = await makeApp()
        service.messageSource.setFailure(RimuError.NotFound(message: "the message is gone"))
        await model.open(1)
        await model.perform(.showHeaders)
        let window: MessageSourceModel = try XCTUnwrap(model.sources.windows.first)
        guard case .failed(let reason) = window.content else {
            return XCTFail("expected a failure, got \(window.content)")
        }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertNil(window.copyText)
        XCTAssertEqual(window.caption, "")
    }

    /// The center forgets a closed window and its focus, and ignores unknown windows.
    func testTheCenterForgetsClosedWindows() {
        let service: FakeMailService = FakeMailService()
        let center: MessageSourceCenter = MessageSourceCenter()
        let first = center.open(messageID: 1, title: "A", subject: "A", view: .headers, service: service)
        let second = center.open(messageID: 2, title: "B", subject: "B", view: .raw, service: service)
        XCTAssertTrue(first.isNew && second.isNew)
        XCTAssertEqual(center.takePendingOpen(), [first.window.id, second.window.id])
        center.focus(UUID())
        XCTAssertNil(center.focused)
        center.focus(first.window.id)
        center.blur(second.window.id)
        XCTAssertEqual(center.focused?.id, first.window.id)
        center.windowClosed(first.window.id)
        XCTAssertNil(center.focused)
        XCTAssertNil(center.window(for: first.window.id))
        center.requestWindow(first.window.id)
        XCTAssertTrue(center.pendingOpen.isEmpty)
        XCTAssertFalse(center.open(messageID: 2, title: "B", subject: "B", view: .headers, service: service).isNew)
        XCTAssertEqual(second.window.view, .headers)
    }
}
