import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// From the choice that leads to a question until that is on screen, the
/// keys are the question's: a shortcut pressed while something is counted
/// or read for it changes nothing behind it.
@MainActor
final class QuestionsAheadTests: XCTestCase {
    /// What asks after it counted or read something.
    private enum Question: String, CaseIterable {
        case emptyTrashMenu, emptyTrashLink, emptyTrashPalette, deleteForGoodMenu, deleteForGoodKey, label, deleteFolder

        /// The read it depends on (`FakeMailService.failReads`).
        var read: String {
            switch self {
            case .emptyTrashMenu, .emptyTrashLink, .emptyTrashPalette, .deleteForGoodMenu, .deleteForGoodKey:
                return "plan"
            case .label:
                return "threadLabels"
            case .deleteFolder:
                return "mailboxDeleteSummary"
            }
        }
    }

    /// The Inbox with 7 open, or for what is about rows of the Trash that
    /// with 31 open; a label "Invoices" with a conversation, and Spam.
    ///
    /// - Parameter question: What is asked.
    /// - Returns: The fake and the app.
    private func makeApp(for question: Question) async -> (FakeMailService, AppModel) {
        let (service, model) = await CommandOrderFixtures.makeApp(usesLabels: true)
        service.addMailbox(id: 13, accountID: 1, name: "Spam", kind: .junk)
        service.addMailbox(id: 14, accountID: 1, name: "Invoices", kind: .folder)
        service.addMessages([51], to: 13, read: true)
        service.addMessages([61], to: 14, read: true)
        await model.sidebar.load()
        if question == .deleteForGoodMenu || question == .deleteForGoodKey || question == .emptyTrashLink {
            await model.selectMailbox(12)
            await model.open(31)
        }
        return (service, model)
    }

    /// Choose what asks.
    ///
    /// - Parameters:
    ///   - question: What.
    ///   - model: The app.
    /// - Returns: The task.
    private func choose(_ question: Question, in model: AppModel) throws -> Task<Void, Never> {
        let item: RowMenuItem
        switch question {
        case .emptyTrashMenu:
            model.openRowMenu(.smartMailbox(.trash), at: .zero)
            item = .emptyTrash
        case .emptyTrashLink:
            return model.startEmptyingTrash(.mailboxes([12]))
        case .emptyTrashPalette:
            return model.startPaletteEntry(
                PaletteEntry(
                    id: "empty", title: DeletionText.emptyTrash, icon: .trash, shortcut: nil, section: .actions,
                    action: .emptyTrash(.smart(.trash)), disabledReason: nil))
        case .deleteForGoodMenu:
            model.openRowMenu(.conversation(32), at: .zero)
            item = .deleteForGood
        case .deleteForGoodKey:
            return model.start(.trash)
        case .label:
            model.openRowMenu(.conversation(9), at: .zero)
            item = .label
        case .deleteFolder:
            model.openFolderMenu(.folder(accountID: 1, mailboxID: 14), at: .zero)
            item = .deleteFolder
        }
        return model.startRowMenu(try XCTUnwrap(model.rowMenuPress(item), "\(question): \(model.rowMenu?.entries ?? [])"))
    }

    /// Every mailbox.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The ids in each.
    private func mail(_ service: FakeMailService) -> [[UInt64]] {
        [Int64(10), 11, 12, 13, 14].map { service.ids(in: $0) }
    }

    /// Archive, Delete, Undo and a step pressed in the same moment, and
    /// while it is counted, do nothing; then the question is there. When
    /// the count fails there is none, and the keys are the list's again.
    func testShortcutsActOnNothingUntilTheQuestionIsThere() async throws {
        let pressed: [MailCommand] = [.archive, .trash, .spam, .toggleStar, .snooze, .move, .undo, .next]
        for question in Question.allCases {
            for fails in [false, true] {
                let name: String = "\(question.rawValue), fails: \(fails)"
                let (service, model) = await makeApp(for: question)
                let before: [[UInt64]] = mail(service)
                let cursor: UInt64? = model.list.selectedID
                service.callHold.holdNext()
                if fails {
                    service.failReads(of: [question.read], with: RimuError.Storage(message: "disk I/O error"))
                }
                var tasks: [Task<Void, Never>] = [try choose(question, in: model)]
                if question != .deleteForGoodKey {
                    XCTAssertTrue(model.suspendsWindowShortcuts, "at once: \(name)")
                }
                tasks += pressed.map { model.start($0) }
                try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
                XCTAssertTrue(model.suspendsWindowShortcuts, name)
                XCTAssertFalse(model.isCovered, name)
                tasks += pressed.map { model.start($0) }
                service.callHold.cancel()
                for task in tasks {
                    await task.value
                }
                XCTAssertEqual(mail(service), before, name)
                XCTAssertEqual(model.list.selectedID, cursor, name)
                XCTAssertNil(service.message(7).flatMap { $0.isStarred ? $0 : nil }, name)
                XCTAssertNil(model.snoozePicker, name)
                XCTAssertEqual(model.isCovered, !fails, "\(name): \(WindowOverlay.allCases.filter { $0.isOpen(in: model) })")
                XCTAssertEqual(model.suspendsWindowShortcuts, !fails, name)
                XCTAssertEqual(model.movePicker?.purpose, question == .label && !fails ? .label : nil, name)
                if fails {
                    service.failReads(of: [], with: nil)
                    await model.start(.next).value
                    XCTAssertNotEqual(model.list.selectedID, cursor, "the keys work again: \(name)")
                }
            }
        }
    }

    /// The question of a message window holds back that window's keys only.
    func testAQuestionInAMessageWindow() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.selectMailbox(12)
        await model.openInWindow(31)
        let window: MailTab = try XCTUnwrap(model.messageWindows.windows.first)
        await model.selectMailbox(10)
        await model.open(7)
        model.messageWindows.focus(window.id)
        service.callHold.holdNext()
        let asking: Task<Void, Never> = model.start(.trash)
        try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
        XCTAssertTrue(model.suspendsShortcuts(inMessageWindow: window.id))
        XCTAssertFalse(model.suspendsWindowShortcuts)
        service.callHold.cancel()
        await asking.value
        XCTAssertNotNil(model.deletionRequest(inMessageWindow: window.id))
        XCTAssertTrue(model.suspendsShortcuts(inMessageWindow: window.id))
        model.cancelDeletion(inMessageWindow: window.id)
        XCTAssertFalse(model.suspendsShortcuts(inMessageWindow: window.id))
    }

    /// Nothing to ask about: the keys are the list's again.
    func testNoQuestionFreesTheKeys() async throws {
        let (service, model) = await makeApp(for: .label)
        await model.startEmptyingTrash(.mailboxes([10])).value
        XCTAssertFalse(model.suspendsWindowShortcuts, "no Trash")
        await model.start(.archive).value
        XCTAssertFalse(service.ids(in: 10).contains(7))
    }
}
