import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// An Undo that worked in the core, but whose result cannot be opened or
/// shown: what was given after it is dropped, and the reason stays on screen.
@MainActor
final class UndoNotShownTests: XCTestCase {
    /// What was taken back.
    private enum Unshown: String, CaseIterable {
        case inviteAnswer, remoteSender, senderBlock, senderAddress, rule, template, savedSearch

        /// The read that shows it.
        var read: String {
            switch self {
            case .inviteAnswer: return "inviteCard"
            case .remoteSender: return "remoteSenders"
            case .senderBlock: return "blockedSenders"
            case .senderAddress: return "accounts"
            case .rule: return "rules"
            case .template: return "templates"
            case .savedSearch: return "savedSearches"
            }
        }
    }

    /// Any error of the core.
    private let failure: RimuError = RimuError.Storage(message: "disk I/O error")

    /// Offer Undo of something the core can take back.
    ///
    /// - Parameters:
    ///   - unshown: What.
    ///   - service: The fake.
    /// - Returns: The offer's kind.
    private func kind(_ unshown: Unshown, _ service: FakeMailService) -> UndoOffer.Kind {
        switch unshown {
        case .inviteAnswer:
            service.addOutboxEntry(id: 60, accountID: 1, subject: "Accepted", to: [])
            return .inviteAnswer(outboxID: 60, messageID: 7, previous: nil)
        case .remoteSender:
            return .remoteSender(address: "list@example.com")
        case .senderBlock:
            return .senderBlock(address: "list@example.com", wasBlocked: true, inSettings: false)
        case .senderAddress:
            return .senderAddress(accountID: 1, email: "alias@example.com", displayName: "", wasDefault: false)
        case .rule:
            return .ruleRemoved(
                RemovedRule(
                    rule: RuleInfo(
                        id: 5, accountId: 1, name: "Lists", enabled: true, mode: .all, position: 1, conditions: [], actions: []),
                    order: [5]))
        case .template:
            return .templateRemoved(TemplateInfo(id: 5, name: "Thanks", subject: "", markdown: "", files: []))
        case .savedSearch:
            return .savedSearchRemoved(SavedSearchInfo(id: 5, name: "Anna", query: "anna", sort: .newestFirst, position: 1))
        }
    }

    /// The list or card with what came back cannot be read again: Delete
    /// given right after the Undo, from the bar and from the key, takes nothing.
    func testWhatCannotBeShownAgainDropsTheNext() async throws {
        for unshown in Unshown.allCases {
            for isFromBar in [true, false] {
                let name: String = "\(unshown.rawValue), \(isFromBar ? "bar" : "key")"
                let (service, model) = await CommandOrderFixtures.makeApp()
                model.undo.present(
                    UndoOffer(kind: kind(unshown, service), label: "Done", accountID: 1), lifetime: .seconds(60))
                service.failReads(of: [unshown.read], with: failure)
                let tasks: [Task<Void, Never>] = [
                    isFromBar ? model.startUndoFromBar() : model.start(.undo), model.start(.trash),
                ]
                for task in tasks {
                    await task.value
                }
                XCTAssertEqual(service.ids(in: 10), [7, 8, 9], name)
                XCTAssertEqual(model.reader.state.row?.id, 7, name)
                XCTAssertEqual(model.notice?.contains("disk I/O error"), true, "why: \(name)")
                XCTAssertNil(model.commandOrder.running, name)
                service.failReads(of: [], with: nil)
                // The next one, given when that is known, is done.
                await model.start(.trash).value
                XCTAssertEqual(service.ids(in: 10), [8, 9], name)
            }
        }
    }

    /// Take a scheduled message back while an Archive runs, open its draft
    /// and close it again before the Undo can show it.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - model: The app.
    ///   - meanwhile: What else happens before the Archive ends.
    private func undoScheduled(
        _ service: FakeMailService, _ model: AppModel, meanwhile: (ComposeModel, Int64) async throws -> Void
    ) async throws {
        await model.start(.compose).value
        let written: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        CommandOrderFixtures.returnFromWindows(in: model)
        written.setAddresses(.to, "anna@example.com")
        written.setSubject("Later")
        _ = await written.send(at: Date(timeIntervalSince1970: 1_900_000_000))
        await model.queuedRefreshTask?.value
        let offer: UndoOffer = try XCTUnwrap(model.undo.offer)
        let hold: HeldCall = HeldCall()
        service.archiveThreadHook = { hold.wait() }
        model.openRowMenu(.conversation(9), at: .zero)
        var tasks: [Task<Void, Never>] = [model.startRowMenu(model.rowMenuPress(.archive))]
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        tasks.append(model.startUndo(of: offer))
        try await QuickReplyFixtures.waitUntil { (try? service.drafts().count) == 1 }
        let draftID: Int64 = try XCTUnwrap(try service.drafts().first).id
        await model.openSavedDraft(draftID)
        CommandOrderFixtures.returnFromWindows(in: model)
        let opened: ComposeModel = try XCTUnwrap(model.editor(ofDraft: draftID))
        try await meanwhile(opened, draftID)
        tasks.append(model.start(.trash))
        hold.release()
        for task in tasks {
            await task.value
        }
    }

    /// The draft a scheduled message became cannot be read: Delete given
    /// after the Undo takes nothing, the draft and the reason stay.
    func testADraftThatCannotBeOpenedDropsTheNext() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        var closed: ComposeModel?
        try await undoScheduled(service, model) { editor, _ in
            await model.compose.closeWindow(editor)
            closed = editor
            service.cancelledLookupError = failure
        }
        XCTAssertNotNil(closed)
        XCTAssertEqual(service.ids(in: 10), [7, 8])
        XCTAssertEqual(model.reader.state.row?.id, 7)
        XCTAssertEqual(try service.drafts().map(\.subject), ["Later"])
        XCTAssertEqual(model.notice?.hasPrefix("Could not open the draft"), true)
        XCTAssertEqual(model.compose.pendingOpen, [])
    }

    /// The draft was sent again before the Undo could show it: nothing is
    /// left to open, and the next command is done.
    func testADraftSentAgainIsNotAFailure() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        var second: Int64?
        try await undoScheduled(service, model) { editor, _ in second = await editor.send() }
        XCTAssertEqual(service.ids(in: 10), [8])
        XCTAssertEqual(try service.outbox(accountId: 1).map(\.id), [try XCTUnwrap(second)])
        XCTAssertEqual(try service.drafts().count, 0)
        XCTAssertNil(model.notice)
    }

    /// What an Undo opens in a window of its own.
    private enum Opened: String, CaseIterable {
        case send, scheduled, discarded
    }

    /// Write a message, and send, schedule or discard it.
    ///
    /// - Parameters:
    ///   - opened: What becomes of it.
    ///   - model: The app.
    /// - Returns: Its editor.
    private func finishWriting(_ opened: Opened, _ model: AppModel) async throws -> ComposeModel {
        await model.start(.compose).value
        let written: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        _ = model.compose.takePendingOpen()
        model.compose.windowBecameKey(written.id)
        written.setAddresses(.to, "anna@example.com")
        written.setSubject("Later")
        switch opened {
        case .send:
            _ = await written.send()
        case .scheduled:
            _ = await written.send(at: Date(timeIntervalSince1970: 1_900_000_000))
        case .discarded:
            await written.discard()
        }
        await model.queuedRefreshTask?.value
        model.compose.windowLostKeyboard(written.id)
        return written
    }

    /// Undo opens a compose window: a command for the mail behind it, given
    /// at once or before the window has the keyboard, acts on nothing. Once
    /// the user is back in the list it acts again.
    func testWhatUndoOpensHasTheKeys() async throws {
        let commands: [MailCommand] = [
            .trash, .archive, .spam, .snooze, .move, .label, .toggleStar, .markUnread, .next, .undo, .closeTab,
        ]
        for opened in Opened.allCases {
            for command in commands {
                for isAtOnce in [true, false] {
                    let name: String = "\(opened.rawValue), \(command), at once: \(isAtOnce)"
                    let (service, model) = await CommandOrderFixtures.makeApp(usesLabels: true)
                    await model.start(.archive).value
                    _ = try await finishWriting(opened, model)
                    let undoing: Task<Void, Never> = model.start(.undo)
                    if !isAtOnce {
                        await undoing.value
                        XCTAssertTrue(model.suspendsWindowShortcuts, name)
                    }
                    await model.start(command).value
                    await undoing.value
                    XCTAssertEqual(service.ids(in: 10), [8, 9], name)
                    XCTAssertEqual(model.list.selectedID, 8, name)
                    XCTAssertEqual(service.message(8)?.isStarred, false, name)
                    XCTAssertEqual(service.message(8)?.isRead, true, name)
                    XCTAssertFalse(model.isCovered, name)
                    let window: UUID = try XCTUnwrap(model.compose.pendingOpen.last, name)
                    model.compose.windowBecameKey(window)
                    XCTAssertFalse(model.suspendsWindowShortcuts, name)
                    model.compose.windowLostKeyboard(window)
                    await model.start(.trash).value
                    XCTAssertEqual(service.ids(in: 10), [9], name)
                }
            }
        }
    }

    /// A row clicked before the window is there has the keys.
    func testARowClickedBeforeTheWindowOpensHasTheKeys() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        _ = try await finishWriting(.send, model)
        await model.start(.undo).value
        let click: Task<Void, Never> = model.startClick(9, .activate)
        await model.start(.trash).value
        await click.value
        XCTAssertEqual(service.ids(in: 10), [7, 8])
    }

    /// Undo opens the reply box again: Delete given at once is not about the conversation it is in.
    func testAReplyBoxThatComesBackDropsTheNext() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.openQuickReply(.reply)
        let editor: ComposeModel = try XCTUnwrap(model.reader.quickReply?.compose)
        editor.setAddresses(.to, "anna@example.com")
        _ = await editor.send()
        await model.queuedRefreshTask?.value
        let undoing: Task<Void, Never> = model.start(.undo)
        await model.start(.trash).value
        await undoing.value
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        XCTAssertEqual(model.reader.quickReply?.isOpen, true)
    }
}
