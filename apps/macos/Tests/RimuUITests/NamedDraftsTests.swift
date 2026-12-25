import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// "Keep Draft in <Account>" for a draft whose editor closes after the
/// Remove dialog named it, over the real core in temporary data directories
/// and, where the removal is held, over the fake. The Keychain is not touched.
@MainActor
final class NamedDraftsTests: XCTestCase {
    /// The real core's data directory.
    private var directory: URL!

    /// Name the directory; the core creates it.
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-drafts-\(UUID().uuidString)")
    }

    /// Remove the directory.
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Open the real core, again when a core before it is just closing.
    ///
    /// - Returns: The service.
    private func openCore() async throws -> RimuMailService {
        for _ in 0..<500 {
            do {
                return try RimuMailService.open(dataDirectory: directory, semantic: false)
            } catch OpenError.InUse {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        return try RimuMailService.open(dataDirectory: directory, semantic: false)
    }

    /// A model that keeps preferences and secrets in memory.
    ///
    /// - Parameter service: The core.
    /// - Returns: The model, with its accounts loaded.
    private func makeModel(_ service: MailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(
                dataDirectory: directory, writer: { _, _, _ in }, remover: { _, _ in }, keychain: { _, _ in nil }),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}))
        await model.sidebar.load()
        return model
    }

    /// Add the accounts "work" and "personal" to a new store.
    ///
    /// - Parameter service: The core.
    /// - Returns: Their ids.
    private func addAccounts(_ service: RimuMailService) throws -> (work: Int64, personal: Int64) {
        let ids: [Int64] = try ["work", "personal"].map { name in
            try service.addAccount(
                email: "\(name)@example.com", username: "\(name)@example.com", displayName: name,
                servers: ServerInfo(imapHost: "imap.invalid", imapPort: 993, smtpHost: "smtp.invalid", smtpPort: 465),
                auth: .password)
        }
        return (ids[0], ids[1])
    }

    /// A fake with the accounts 1 and 2, and a model over it.
    ///
    /// - Returns: Both.
    private func makeFake() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "work@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addAccount(id: 2, email: "personal@example.com", displayName: "Personal")
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        return (service, await makeModel(service))
    }

    /// Write a draft with an attachment in a compose window and save it. The
    /// editor is not returned, so that only the app holds it.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - accountID: Its account.
    /// - Returns: The editor's id.
    private func write(_ model: AppModel, from accountID: Int64) async throws -> UUID {
        let account: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == accountID })
        model.openCompose(ComposeDraft.new(from: account), focus: .to)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        editor.setSubject("Roadmap")
        editor.setMarkdown("Words")
        editor.attach([IncomingFile(filename: "plan.txt", mime: "text/plain", data: Data("the plan".utf8))])
        await editor.saveNow()
        XCTAssertNil(editor.saveError)
        return editor.id
    }

    /// Close a compose window as the user does.
    ///
    /// - Parameters:
    ///   - id: The editor.
    ///   - model: The app.
    private func close(_ id: UUID, in model: AppModel) async throws {
        await model.compose.closeWindow(try XCTUnwrap(model.compose.model(for: id)))
        XCTAssertNil(model.compose.model(for: id))
    }

    /// Check that the store holds the draft once, in an account, whole.
    ///
    /// - Parameters:
    ///   - service: The core.
    ///   - accountID: The account.
    private func assertKept(_ service: MailService, in accountID: Int64, line: UInt = #line) throws {
        let entries: [DraftEntry] = try service.drafts()
        XCTAssertEqual(entries.map(\.accountId), [accountID], line: line)
        let draft: DraftInfo = try service.loadDraft(draftId: try XCTUnwrap(entries.first, line: line).id)
        XCTAssertEqual(draft.subject, "Roadmap", line: line)
        XCTAssertTrue(draft.markdown.hasPrefix("Words"), line: line)
        XCTAssertEqual(draft.attachments.map(\.filename), ["plan.txt"], line: line)
        XCTAssertEqual(draft.attachments.map(\.data), [Data("the plan".utf8)], line: line)
    }

    /// Remove "work" in the real core with Keep, closing the draft's window
    /// before the answer or once the removal runs.
    ///
    /// - Parameter closesFirst: Whether it closes before the answer.
    /// - Returns: The account that keeps the draft; the core is closed.
    private func keepInRealCore(closesFirst: Bool) async throws -> Int64 {
        let service: RimuMailService = try await openCore()
        let (work, personal): (Int64, Int64) = try addAccounts(service)
        let model: AppModel = await makeModel(service)
        let id: UUID = try await write(model, from: work)
        model.askToRemove(work)
        if closesFirst {
            try await close(id, in: model)
        }
        let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: true) }
        if !closesFirst {
            // Looked at after every step of the app: this removal takes milliseconds.
            while model.accountRemovals[work] == nil, model.settings.removalRequest != nil {
                await Task.yield()
            }
            if let editor = model.compose.model(for: id) {
                await model.compose.closeWindow(editor)
            }
        }
        let outcome: RemovalOutcome = await removal.value
        XCTAssertEqual(outcome, .removed)
        XCTAssertTrue(model.compose.models.isEmpty, "no editor stays behind")
        try assertKept(service, in: personal)
        return personal
    }

    /// A window closed before the answer or during the removal: the store
    /// holds the draft in the other account, also when it is opened again.
    func testKeepAfterTheWindowClosed() async throws {
        for closesFirst in [true, false] {
            directory = directory.deletingLastPathComponent().appendingPathComponent("rimu-drafts-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let keeper: Int64 = try await keepInRealCore(closesFirst: closesFirst)
            try assertKept(try await openCore(), in: keeper)
        }
    }

    /// A window closed while the core deletes the account's data.
    func testKeepWhenTheWindowClosesDuringTheRemoval() async throws {
        let (service, model) = await makeFake()
        let id: UUID = try await write(model, from: 1)
        model.askToRemove(1)
        service.holdRemoval()
        let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: true) }
        try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
        try await close(id, in: model)
        service.releaseRemoval()
        let outcome: RemovalOutcome = await removal.value
        XCTAssertEqual(outcome, .removed)
        try assertKept(service, in: 2)
        XCTAssertTrue(model.compose.models.isEmpty)
        XCTAssertTrue(model.settings.namedDrafts.named(for: 1).isEmpty)
    }

    /// The draft was opened again and changed after its first window closed:
    /// the dialog asks again, and what is kept is what was written last.
    func testTheLastVersionIsKept() async throws {
        let (service, model) = await makeFake()
        let id: UUID = try await write(model, from: 1)
        model.askToRemove(1)
        try await close(id, in: model)
        let saved: Int64 = try XCTUnwrap(try service.drafts().first?.id)
        await model.openSavedDraft(saved)
        let first: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(first, .notRemoved)
        XCTAssertEqual(model.settings.removalRequest?.drafts.count, 1)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        editor.setMarkdown("Words, more of them")
        try await close(editor.id, in: model)
        let second: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(second, .removed)
        try assertKept(service, in: 2)
        XCTAssertTrue(try service.loadDraft(draftId: try XCTUnwrap(try service.drafts().first?.id)).markdown.contains("more"))
    }

    /// The draft is closed, opened again, changed and closed again while the
    /// core removes the account: the last version is kept, once, in the
    /// account the dialog named or the one the user chose in the second window.
    func testTheLastVersionWrittenDuringTheRemovalIsKept() async throws {
        for chosen in [Int64?.none, 3] {
            let (service, model) = await makeFake()
            service.addAccount(id: 3, email: "club@example.com", displayName: "Club")
            service.addMailbox(id: 30, accountID: 3, name: "INBOX", kind: .inbox)
            await model.sidebar.load()
            let id: UUID = try await write(model, from: 1)
            let saved: Int64 = try XCTUnwrap(try service.drafts().first?.id)
            model.askToRemove(1)
            service.holdRemoval()
            let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: true) }
            try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
            try await close(id, in: model)
            await model.openSavedDraft(saved)
            let second: UUID = try {
                let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
                XCTAssertNotEqual(editor.id, id)
                editor.setMarkdown("Words, more of them")
                editor.attach([IncomingFile(filename: "map.txt", mime: "text/plain", data: Data("a map".utf8))])
                if let chosen {
                    editor.chooseFrom(accountID: chosen, email: "club@example.com")
                }
                return editor.id
            }()
            try await close(second, in: model)
            service.releaseRemoval()
            let outcome: RemovalOutcome = await removal.value
            XCTAssertEqual(outcome, .removed)

            let entry: DraftEntry = try XCTUnwrap(try service.drafts().first)
            XCTAssertEqual(try service.drafts().map(\.accountId), [chosen ?? 2])
            let draft: DraftInfo = try service.loadDraft(draftId: entry.id)
            XCTAssertTrue(draft.markdown.contains("more of them"))
            XCTAssertEqual(draft.attachments.map(\.filename), ["plan.txt", "map.txt"])
            await model.refreshDrafts()
            XCTAssertEqual(model.drafts.map(\.id), [entry.id], "the list shows the one there is")
            XCTAssertTrue(model.compose.models.isEmpty)
        }
    }

    /// Another account was chosen in the draft, but not saved yet when its
    /// saved version went with the old account: it is saved in the new one.
    func testAnAccountChosenJustBeforeTheRemoval() async throws {
        let service: RimuMailService = try await openCore()
        let (work, personal): (Int64, Int64) = try addAccounts(service)
        let model: AppModel = await makeModel(service)
        let id: UUID = try await write(model, from: work)
        model.compose.model(for: id)?.chooseFrom(accountID: personal, email: "personal@example.com")
        model.askToRemove(work)
        XCTAssertNil(model.settings.removalRequest?.draftsText)
        let outcome: RemovalOutcome = await model.confirmRemoval()
        XCTAssertEqual(outcome, .removed)
        try await close(id, in: model)
        try assertKept(service, in: personal)
        await model.refreshDrafts()
        XCTAssertEqual(model.drafts.count, 1)
    }

    /// A quick reply is named, its box closes and the removal fails: Retry
    /// asks about it again, and Keep keeps it.
    func testRetryNamesAClosedBox() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "work@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        service.addAccount(id: 2, email: "personal@example.com", displayName: "Personal")
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Words of mine")
        await quick.compose.saveNow()
        model.askToRemove(1)
        model.closeQuickReply()
        service.failRemove(with: RimuError.Storage(message: "database is locked"))
        let failed: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(failed, .failed)
        service.failRemove(with: nil)
        let retried: RemovalOutcome = await model.retryRemoval()
        XCTAssertEqual(retried, .notRemoved)
        XCTAssertEqual(service.removedAccounts, [])
        XCTAssertEqual(model.settings.removalRequest?.drafts.map(\.id), [quick.compose.id])
        let outcome: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(outcome, .removed)
        let entries: [DraftEntry] = try service.drafts()
        XCTAssertEqual(entries.map(\.accountId), [2])
        XCTAssertTrue(try service.loadDraft(draftId: try XCTUnwrap(entries.first).id).markdown.contains("Words of mine"))
    }

    /// Nothing is left of what was named: Retry still asks before it removes anything.
    func testRetryAsksWhenTheNamedDraftIsGone() async throws {
        let (service, model) = await makeFake()
        let id: UUID = try await write(model, from: 1)
        model.askToRemove(1)
        service.failRemove(with: RimuError.Storage(message: "database is locked"))
        _ = await model.confirmRemoval(keepsDrafts: true)
        service.failRemove(with: nil)
        await model.compose.model(for: id)?.discard()
        let retried: RemovalOutcome = await model.retryRemoval()
        XCTAssertEqual(retried, .notRemoved)
        XCTAssertEqual(model.settings.removalRequest?.drafts, [])
        let outcome: RemovalOutcome = await model.confirmRemoval()
        XCTAssertEqual(outcome, .removed)
    }

    /// A draft the user discarded after the dialog named it stays gone.
    func testADiscardedDraftStaysGone() async throws {
        let (service, model) = await makeFake()
        let id: UUID = try await write(model, from: 1)
        model.askToRemove(1)
        await model.compose.model(for: id)?.discard()
        let outcome: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(outcome, .removed)
        XCTAssertEqual(try service.drafts().count, 0)
    }

    /// Remove deletes a named draft whose window closed.
    func testRemoveDeletesAClosedDraft() async throws {
        let (service, model) = await makeFake()
        let id: UUID = try await write(model, from: 1)
        model.askToRemove(1)
        try await close(id, in: model)
        let outcome: RemovalOutcome = await model.confirmRemoval()
        XCTAssertEqual(outcome, .removed)
        XCTAssertEqual(try service.drafts().count, 0)
        XCTAssertTrue(model.compose.models.isEmpty)
    }

    /// When the removal fails the draft is as it was, and Retry names it again.
    func testRetryNamesAClosedDraft() async throws {
        let (service, model) = await makeFake()
        let id: UUID = try await write(model, from: 1)
        model.askToRemove(1)
        try await close(id, in: model)
        service.failRemove(with: RimuError.Storage(message: "database is locked"))
        let failed: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(failed, .failed)
        XCTAssertTrue(model.compose.models.isEmpty)
        try assertKept(service, in: 1)
        service.failRemove(with: nil)
        let retried: RemovalOutcome = await model.retryRemoval()
        XCTAssertEqual(retried, .notRemoved)
        XCTAssertEqual(model.settings.removalRequest?.draftsText, "1 open draft: “Roadmap”.")
        let outcome: RemovalOutcome = await model.confirmRemoval(keepsDrafts: true)
        XCTAssertEqual(outcome, .removed)
        try assertKept(service, in: 2)
    }
}
