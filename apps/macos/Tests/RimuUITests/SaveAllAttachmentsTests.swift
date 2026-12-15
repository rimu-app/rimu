import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// "Save All…": the names files get, the two-or-more rule, when the File
/// menu's command is available, the folder that is remembered, what is
/// written, and the toast or notice afterwards.
@MainActor
final class SaveAllAttachmentsTests: XCTestCase {
    /// A folder picker that answers with a set folder and records where it was opened.
    @MainActor
    private final class RecordingFolderPanel: AttachmentFolderPanel {
        /// The folders the picker was opened in, in order.
        private(set) var starts: [URL] = []
        /// The folder the next call picks; `nil` cancels.
        var answer: URL?

        /// Record the start folder and answer.
        ///
        /// - Parameter start: The folder the picker opens in.
        /// - Returns: `answer`.
        func folder(startingIn start: URL) async -> URL? {
            starts.append(start)
            return answer
        }
    }

    /// The files "Show in Finder" was asked to show.
    @MainActor
    private final class Revealed {
        /// Each call's files.
        var calls: [[URL]] = []
    }

    /// A scratch folder of this test, removed afterwards.
    private var folder: URL = FileManager.default.temporaryDirectory

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-saveall-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The invoice and the timesheet of the Figma frame.
    private static let twoFiles: [AttachmentFile] = [
        AttachmentFile(filename: "invoice-2026-114.pdf", mime: "application/pdf", data: Data("pdf".utf8)),
        AttachmentFile(filename: "timesheet-november.csv", mime: "text/csv", data: Data("csv".utf8)),
    ]

    /// Give a message attachments: the files, and the details the reader shows chips from.
    ///
    /// - Parameters:
    ///   - files: The files.
    ///   - id: The message.
    ///   - service: The fake.
    private func attach(_ files: [AttachmentFile], to id: UInt64, in service: FakeMailService) {
        service.setAttachments(files, for: id)
        service.setDetails(
            MessageDetailsInfo(
                from: [Person(name: "Anna", email: "anna@example.com")], to: [Person(name: "Me", email: "me@example.com")],
                cc: [], subject: "Subject \(id)", attachments: Self.infos(files), mailboxId: 10),
            for: id)
    }

    /// What the chips know of some files.
    ///
    /// - Parameter files: The files.
    /// - Returns: Name, type and size of each.
    private static func infos(_ files: [AttachmentFile]) -> [AttachmentInfo] {
        files.map { AttachmentInfo(filename: $0.filename, mime: $0.mime, size: UInt64($0.data.count)) }
    }

    /// Work's inbox with messages 1 (two attachments), 2 (one) and 3 (none).
    ///
    /// - Returns: The fake, the folder picker, the revealed files, the preferences and the model.
    private func makeApp() async -> (FakeMailService, RecordingFolderPanel, Revealed, MemoryPreferences, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "w@work.example", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10)
        attach(Self.twoFiles, to: 1, in: service)
        attach([Self.twoFiles[0]], to: 2, in: service)
        let panel: RecordingFolderPanel = RecordingFolderPanel()
        let revealed: Revealed = Revealed()
        let preferences: MemoryPreferences = MemoryPreferences()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            attachmentSession: AttachmentSession(base: folder.appendingPathComponent("session")),
            environment: AppEnvironment(
                preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, folderPanel: panel,
                revealFiles: { revealed.calls.append($0) })
        )
        await model.loadInitialState()
        await model.selectMailbox(10)
        return (service, panel, revealed, preferences, model)
    }

    /// The names in a folder, sorted, without the session folder of the test.
    ///
    /// - Parameter directory: The folder.
    /// - Returns: The file names.
    private func names(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0 != "session" }.sorted()
    }

    /// A new empty folder inside the scratch folder.
    ///
    /// - Parameter name: Its name.
    /// - Returns: The folder.
    private func makeFolder(_ name: String) throws -> URL {
        let url: URL = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Names

    /// A number goes before the extension, at the end of a name without one.
    func testNumberedNames() {
        XCTAssertEqual(AttachmentSaveNames.numbered("invoice-2026-114.pdf", 1), "invoice-2026-114.pdf")
        XCTAssertEqual(AttachmentSaveNames.numbered("invoice-2026-114.pdf", 2), "invoice-2026-114 2.pdf")
        XCTAssertEqual(AttachmentSaveNames.numbered("invoice-2026-114.pdf", 12), "invoice-2026-114 12.pdf")
        XCTAssertEqual(AttachmentSaveNames.numbered("README", 2), "README 2")
        XCTAssertEqual(AttachmentSaveNames.numbered("archive.tar.gz", 3), "archive.tar 3.gz")
        XCTAssertEqual(AttachmentSaveNames.numbered("report 2.pdf", 2), "report 2 2.pdf")
    }

    /// The base name is made safe; a message that gives none is "Untitled".
    func testBaseNames() {
        XCTAssertEqual(AttachmentSaveNames.base(""), "Untitled")
        XCTAssertEqual(AttachmentSaveNames.base("a/b:c.txt"), "a_b_c.txt")
        XCTAssertEqual(AttachmentSaveNames.base("../../etc/passwd"), "_.._etc_passwd")
        XCTAssertEqual(AttachmentSaveNames.base(".hidden"), "hidden")
    }

    /// A taken name gets the first free number; the file that was there is left alone.
    func testSaveNumberedSkipsExistingFiles() throws {
        let session: AttachmentSession = AttachmentSession(base: folder.appendingPathComponent("session"))
        let target: URL = try makeFolder("target")
        try Data("old".utf8).write(to: target.appendingPathComponent("a.pdf"))
        try Data("old 2".utf8).write(to: target.appendingPathComponent("a 2.pdf"))
        let written: URL = try session.saveNumbered(Data("new".utf8), name: "a.pdf", in: target)
        XCTAssertEqual(written.lastPathComponent, "a 3.pdf")
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("a.pdf")), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("a 2.pdf")), Data("old 2".utf8))
        XCTAssertEqual(try Data(contentsOf: written), Data("new".utf8))
        XCTAssertTrue(SystemQuarantine().isMarked(written), "marked as downloaded, like Save As…")
        XCTAssertEqual(try names(in: target), ["a 2.pdf", "a 3.pdf", "a.pdf"], "no staging folder is left")
        XCTAssertEqual(try session.saveNumbered(Data(), name: "README", in: target).lastPathComponent, "README")
        XCTAssertEqual(try session.saveNumbered(Data(), name: "README", in: target).lastPathComponent, "README 2")
    }

    // MARK: The rule and the command

    /// Two or more attachments get "Save All…"; one or none do not.
    func testTwoOrMore() {
        XCTAssertFalse(AppModel.offersSaveAll(count: 0))
        XCTAssertFalse(AppModel.offersSaveAll(count: 1))
        XCTAssertTrue(AppModel.offersSaveAll(count: 2))
        XCTAssertTrue(AppModel.offersSaveAll(count: 7))
    }

    /// The command's title, no key in any preset, a palette action, and it runs on a file's message.
    func testCommandPresentation() {
        let command: MailCommand = .saveAllAttachments
        XCTAssertEqual(command.title, "Save All Attachments…")
        XCTAssertEqual(command.shortcutLabel, "")
        XCTAssertNil(command.menuShortcut)
        for preset in KeymapPreset.allCases {
            XCTAssertEqual(Keymap.chords(for: command, in: preset), [], "\(preset)")
            XCTAssertEqual(command.shortcutLabel(in: preset), "", "\(preset)")
        }
        XCTAssertEqual(AppModel.paletteSection(of: command), .actions)
        XCTAssertTrue(AppModel.runsInMessageWindow(command))
        XCTAssertTrue(AppModel.runsOnMessageFile(command))
        XCTAssertFalse(AppModel.actsThroughMailbox(command))
        XCTAssertFalse(AppModel.actsOnSourceWindow(command))
    }

    /// Unavailable with nothing open, with several selected and for a
    /// message with fewer than two attachments; nothing is asked then.
    func testAvailability() async {
        let (_, panel, _, _, model) = await makeApp()
        panel.answer = folder
        XCTAssertEqual(model.unavailableReason(.saveAllAttachments), "Open a message first")
        await model.perform(.saveAllAttachments)
        await model.open(2)
        XCTAssertEqual(model.unavailableReason(.saveAllAttachments), "The message has fewer than two attachments")
        await model.perform(.saveAllAttachments)
        await model.open(3)
        XCTAssertEqual(model.unavailableReason(.saveAllAttachments), "The message has fewer than two attachments")
        await model.open(1)
        XCTAssertNil(model.unavailableReason(.saveAllAttachments))
        XCTAssertTrue(model.canPerform(.saveAllAttachments))
        await model.toggleSelection(1)
        await model.toggleSelection(2)
        XCTAssertEqual(model.unavailableReason(.saveAllAttachments), "Not for several conversations")
        await model.perform(.saveAllAttachments)
        XCTAssertTrue(panel.starts.isEmpty)
    }

    // MARK: Saving

    /// The command saves every attachment of the open message under its
    /// own name and shows the toast with "Show in Finder".
    func testTheCommandSavesEveryAttachment() async throws {
        let (_, panel, revealed, _, model) = await makeApp()
        let target: URL = try makeFolder("Invoices")
        panel.answer = target
        await model.open(1)
        await model.perform(.saveAllAttachments)
        XCTAssertEqual(try names(in: target), ["invoice-2026-114.pdf", "timesheet-november.csv"])
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("timesheet-november.csv")), Data("csv".utf8))
        XCTAssertTrue(SystemQuarantine().isMarked(target.appendingPathComponent("invoice-2026-114.pdf")))
        let offer: UndoOffer = try XCTUnwrap(model.undo.offer)
        XCTAssertEqual(offer.label, "Saved 2 files to Invoices")
        XCTAssertFalse(UndoToastStyle.offersUndo(offer))
        let files: [URL] = try XCTUnwrap(UndoToastStyle.savedFiles(offer))
        XCTAssertEqual(files.map(\.lastPathComponent), ["invoice-2026-114.pdf", "timesheet-november.csv"])
        XCTAssertNil(model.undo.newest, "nothing to undo with z")
        XCTAssertNil(model.notice)
        model.showSavedFiles(files)
        XCTAssertEqual(revealed.calls, [files])
        XCTAssertNil(model.undo.offer, "the toast closes")
    }

    /// Saving twice into one folder numbers the second set; nothing is replaced.
    func testASecondSaveNumbersTheFiles() async throws {
        let (_, _, _, _, model) = await makeApp()
        let target: URL = try makeFolder("target")
        let attachments: [AttachmentInfo] = Self.infos(Self.twoFiles)
        await model.saveAllAttachments(from: .message(1), attachments: attachments, to: target)
        let second: SaveAllResult = await model.saveAllAttachments(from: .message(1), attachments: attachments, to: target)
        XCTAssertEqual(
            try names(in: target),
            ["invoice-2026-114 2.pdf", "invoice-2026-114.pdf", "timesheet-november 2.csv", "timesheet-november.csv"])
        XCTAssertEqual(second.saved.map(\.lastPathComponent), ["invoice-2026-114 2.pdf", "timesheet-november 2.csv"])
        XCTAssertTrue(second.failures.isEmpty)
    }

    /// Attachments that share a name, have none or are of a risky type are
    /// all saved, each under a name of its own.
    func testSharedEmptyAndRiskyNames() async throws {
        let (service, _, _, _, model) = await makeApp()
        let files: [AttachmentFile] = [
            AttachmentFile(filename: "scan.pdf", mime: "application/pdf", data: Data("1".utf8)),
            AttachmentFile(filename: "scan.pdf", mime: "application/pdf", data: Data("2".utf8)),
            AttachmentFile(filename: "", mime: "application/octet-stream", data: Data("3".utf8)),
            AttachmentFile(filename: "", mime: "application/octet-stream", data: Data("4".utf8)),
            AttachmentFile(filename: "setup.command", mime: "application/x-sh", data: Data("5".utf8)),
        ]
        service.addMessages([4], to: 10)
        attach(files, to: 4, in: service)
        XCTAssertTrue(model.attachmentIsSaveOnly(Self.infos(files)[4]))
        let target: URL = try makeFolder("target")
        let result: SaveAllResult = await model.saveAllAttachments(from: .message(4), attachments: Self.infos(files), to: target)
        XCTAssertEqual(
            result.saved.map(\.lastPathComponent), ["scan.pdf", "scan 2.pdf", "Untitled", "Untitled 2", "setup.command"])
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("scan 2.pdf")), Data("2".utf8))
        XCTAssertEqual(model.undo.offer?.label, "Saved 5 files to target")
        let mode: Int = try XCTUnwrap(
            try FileManager.default.attributesOfItem(atPath: target.appendingPathComponent("setup.command").path)[
                .posixPermissions] as? Int)
        XCTAssertEqual(mode & 0o111, 0, "never executable")
    }

    /// A message waiting in the Outbox is saved the same way.
    func testOutboxAttachments() async throws {
        let (service, _, _, _, model) = await makeApp()
        var draft: DraftInfo = try service.replyDraft(messageId: 1, replyAll: false)
        draft.attachments = [
            DraftFile(filename: "a.txt", mime: "text/plain", data: Data("a".utf8), inlineCid: nil),
            DraftFile(filename: "b.txt", mime: "text/plain", data: Data("b".utf8), inlineCid: nil),
        ]
        let outboxID: Int64 = try service.send(draft: draft, savedDraftId: nil, undoSeconds: 0)
        let message: OutgoingMessage = try XCTUnwrap(try service.outgoingMessage(outboxId: outboxID))
        let target: URL = try makeFolder("target")
        let result: SaveAllResult = await model.saveAllAttachments(
            from: .outgoing(outboxID), attachments: message.attachments, to: target)
        XCTAssertEqual(result.saved.map(\.lastPathComponent), ["a.txt", "b.txt"])
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("b.txt")), Data("b".utf8))
    }

    // MARK: Failures

    /// One file that cannot be read: the others are saved and a notice names it.
    func testPartialFailure() async throws {
        let (service, _, _, _, model) = await makeApp()
        // The details list two attachments, the message has only the first.
        service.setAttachments([Self.twoFiles[0]], for: 1)
        let target: URL = try makeFolder("target")
        let result: SaveAllResult = await model.saveAllAttachments(
            from: .message(1), attachments: Self.infos(Self.twoFiles), to: target)
        XCTAssertEqual(result.saved.map(\.lastPathComponent), ["invoice-2026-114.pdf"])
        XCTAssertEqual(result.failures.map(\.name), ["timesheet-november.csv"])
        let notice: String = try XCTUnwrap(model.notice)
        XCTAssertTrue(notice.hasPrefix("Saved 1 of 2 files. Could not save timesheet-november.csv: "), notice)
        XCTAssertNil(model.undo.offer, "no toast")
    }

    /// A folder that cannot be written: nothing is saved and the notice says so.
    func testNothingSaved() async throws {
        let (_, _, _, _, model) = await makeApp()
        let missing: URL = folder.appendingPathComponent("no such folder", isDirectory: true)
        let result: SaveAllResult = await model.saveAllAttachments(
            from: .message(1), attachments: Self.infos(Self.twoFiles), to: missing)
        XCTAssertTrue(result.saved.isEmpty)
        XCTAssertTrue(try XCTUnwrap(model.notice).hasPrefix("Could not save the attachments: "))
        XCTAssertNil(model.undo.offer)
    }

    /// The wording for one, several and all failures, and for one saved file.
    func testWording() {
        let a: URL = URL(fileURLWithPath: "/tmp/a")
        let failure: (String) -> SaveAllResult.Failure = { SaveAllResult.Failure(name: $0, reason: "the disk is full") }
        XCTAssertNil(SaveAllText.failure(SaveAllResult(saved: [a, a], failures: [])))
        XCTAssertEqual(
            SaveAllText.failure(SaveAllResult(saved: [a], failures: [failure("t.csv")])),
            "Saved 1 of 2 files. Could not save t.csv: the disk is full")
        XCTAssertEqual(
            SaveAllText.failure(SaveAllResult(saved: [a], failures: [failure("t.csv"), failure("u.csv"), failure("v.csv")])),
            "Saved 1 of 4 files. Could not save t.csv and 2 more: the disk is full")
        XCTAssertEqual(
            SaveAllText.failure(SaveAllResult(saved: [], failures: [failure("t.csv"), failure("u.csv")])),
            "Could not save the attachments: the disk is full")
        XCTAssertEqual(SaveAllText.saved(count: 2, folder: "Downloads"), "Saved 2 files to Downloads")
        XCTAssertEqual(SaveAllText.saved(count: 1, folder: "Downloads"), "Saved 1 file to Downloads")
        XCTAssertEqual(SaveAllText.link, "Save All…")
        XCTAssertEqual(SaveAllText.linkLabel, "Save all attachments")
        XCTAssertEqual(SaveAllText.showInFinder, "Show in Finder")
    }

    // MARK: The folder

    /// The picker starts in Downloads, then in the folder used last, which
    /// is kept in the preferences; a cancelled picker changes nothing, and a
    /// remembered folder that is gone falls back to Downloads.
    func testTheFolderIsRemembered() async throws {
        let (_, panel, _, preferences, model) = await makeApp()
        let downloads: URL = try XCTUnwrap(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first)
        let attachments: [AttachmentInfo] = Self.infos(Self.twoFiles)
        await model.saveAllAttachments(from: .message(1), attachments: attachments)
        XCTAssertEqual(panel.starts.map(\.path), [downloads.path])
        XCTAssertNil(preferences.object(forKey: AppModel.saveAllFolderKey), "cancelled")
        XCTAssertNil(model.undo.offer)

        let target: URL = try makeFolder("Invoices")
        panel.answer = target
        await model.saveAllAttachments(from: .message(1), attachments: attachments)
        XCTAssertEqual(preferences.object(forKey: AppModel.saveAllFolderKey) as? String, target.standardizedFileURL.path)
        XCTAssertEqual(try names(in: target).count, 2)

        panel.answer = nil
        await model.saveAllAttachments(from: .message(1), attachments: attachments)
        XCTAssertEqual(panel.starts.last?.standardizedFileURL.path, target.standardizedFileURL.path)

        try FileManager.default.removeItem(at: target)
        XCTAssertEqual(model.saveAllStartFolder.path, downloads.path)
    }

    /// With one attachment nothing is asked and nothing saved.
    func testOneAttachmentIsNotSaved() async {
        let (_, panel, _, _, model) = await makeApp()
        panel.answer = folder
        await model.saveAllAttachments(from: .message(2), attachments: Self.infos([Self.twoFiles[0]]))
        XCTAssertTrue(panel.starts.isEmpty)
    }
}
