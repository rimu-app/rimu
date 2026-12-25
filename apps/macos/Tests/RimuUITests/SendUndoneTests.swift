import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Undo Send and what clears up after a send, in every order: what was
/// written last is there once, in an editor, among the drafts or in the Outbox.
@MainActor
final class SendUndoneTests: XCTestCase {
    /// Where a message is written.
    private enum Origin: String, CaseIterable {
        case window, quickReply
    }

    /// Open an editor and write a message to anna@example.com.
    ///
    /// - Parameters:
    ///   - origin: Where.
    ///   - model: The app.
    /// - Returns: The editor.
    private func write(in origin: Origin, _ model: AppModel) async throws -> ComposeModel {
        let editor: ComposeModel
        switch origin {
        case .window:
            await model.start(.compose).value
            editor = try XCTUnwrap(model.compose.models.values.first)
            _ = model.compose.takePendingOpen()
        case .quickReply:
            await model.openQuickReply(.reply)
            editor = try XCTUnwrap(model.reader.quickReply?.compose)
        }
        editor.setAddresses(.to, "anna@example.com")
        editor.setSubject("First")
        return editor
    }

    /// Send from an editor and wait until the message shows.
    ///
    /// - Parameters:
    ///   - editor: The editor.
    ///   - model: The app.
    /// - Returns: The message in the Outbox.
    private func send(_ editor: ComposeModel, _ model: AppModel) async throws -> Int64 {
        let sent: Int64? = await editor.send()
        await model.queuedRefreshTask?.value
        return try XCTUnwrap(sent)
    }

    /// Whether an editor is where it was written.
    ///
    /// - Parameters:
    ///   - editor: The editor.
    ///   - origin: Where it was written.
    ///   - model: The app.
    /// - Returns: `true` when its window was asked for, or its box is open.
    private func isShown(_ editor: ComposeModel, in origin: Origin, _ model: AppModel) -> Bool {
        switch origin {
        case .window:
            return model.compose.model(for: editor.id) === editor && model.compose.pendingOpen == [editor.id]
        case .quickReply:
            return model.reader.quickReply?.compose === editor && model.reader.quickReply?.isOpen == true
        }
    }

    /// The core takes longer to cancel than what clears up after the send
    /// waits: the text is still there when it answers.
    func testASlowCancellationKeepsTheText() async throws {
        for origin in Origin.allCases {
            let (service, model) = await CommandOrderFixtures.makeApp(followUp: .milliseconds(40))
            let editor: ComposeModel = try await write(in: origin, model)
            service.hold("outgoingToDraft", .after)
            _ = try await send(editor, model)
            let undoing: Task<Void, Never> = model.startUndoFromBar()
            try await QuickReplyFixtures.waitUntil { service.isHolding }
            await model.sendFollowUpTask?.value
            XCTAssertNotNil(model.compose.model(for: editor.id), "nothing else holds the text: \(origin.rawValue)")
            service.letGo()
            await undoing.value
            XCTAssertEqual(editor.phase, .editing, origin.rawValue)
            XCTAssertTrue(isShown(editor, in: origin, model), origin.rawValue)
            XCTAssertEqual(try service.drafts().map(\.subject), ["First"], origin.rawValue)
            XCTAssertEqual(try service.outbox(accountId: 1).count, 0, origin.rawValue)
            XCTAssertNil(model.notice, origin.rawValue)
        }
    }

    /// The core says it is too late, after what clears up would have run: the editor goes then.
    func testTooLateLetsTheEditorGo() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp(followUp: .milliseconds(40))
        let editor: ComposeModel = try await write(in: .window, model)
        let sent: Int64 = try await send(editor, model)
        service.markOutgoing(sent, as: .sending)
        service.hold("outgoingToDraft", .after)
        let undoing: Task<Void, Never> = model.startUndoFromBar()
        try await QuickReplyFixtures.waitUntil { service.isHolding }
        await model.sendFollowUpTask?.value
        XCTAssertNotNil(model.compose.model(for: editor.id), "it may still come back")
        service.letGo()
        await undoing.value
        XCTAssertNil(model.compose.model(for: editor.id))
        XCTAssertEqual(model.notice, AppModel.alreadyOnItsWay)
    }

    /// Sent again from the same editor after an Undo: what clears up after
    /// the first send leaves the editor to the second, whose Undo brings the new text back.
    func testClearingUpAfterAnOlderSendLeavesTheNewerOne() async throws {
        for origin in Origin.allCases {
            let (service, model) = await CommandOrderFixtures.makeApp(followUp: .milliseconds(400))
            let editor: ComposeModel = try await write(in: origin, model)
            _ = try await send(editor, model)
            let clearing: Task<Void, Never>? = model.sendFollowUpTask
            await model.startUndoFromBar().value
            _ = model.compose.takePendingOpen()
            editor.setSubject("Second")
            model.general.undoSendSeconds = 10
            let second: Int64 = try await send(editor, model)
            await clearing?.value
            XCTAssertNotNil(model.compose.model(for: editor.id), "nothing else holds the text: \(origin.rawValue)")
            XCTAssertEqual(try service.outbox(accountId: 1).map(\.id), [second], origin.rawValue)

            await model.startUndoFromBar().value
            XCTAssertEqual(editor.draft.subject, "Second", origin.rawValue)
            XCTAssertTrue(isShown(editor, in: origin, model), origin.rawValue)
            XCTAssertEqual(try service.drafts().map(\.subject), ["Second"], origin.rawValue)
            XCTAssertEqual(try service.outbox(accountId: 1).count, 0, origin.rawValue)
            XCTAssertNil(model.notice, origin.rawValue)
        }
    }

    /// Sent again while the Undo of the first send waits to show its draft
    /// (an Archive runs): that Undo leaves the text to the newer send, whether
    /// that one is taken back too, before or after, or not.
    func testAnUndoLeavesTheTextToTheNewerSend() async throws {
        for origin in Origin.allCases {
            for undoesSecond in [nil, true, false] as [Bool?] {
                let name: String = "\(origin.rawValue), second undone while the first waits: \(String(describing: undoesSecond))"
                let (service, model) = await CommandOrderFixtures.makeApp()
                let editor: ComposeModel = try await write(in: origin, model)
                _ = try await send(editor, model)
                let hold: HeldCall = HeldCall()
                service.archiveThreadHook = { hold.wait() }
                model.openRowMenu(.conversation(9), at: .zero)
                var tasks: [Task<Void, Never>] = [model.startRowMenu(model.rowMenuPress(.archive))]
                try await QuickReplyFixtures.waitUntil { hold.isWaiting }
                let offer: UndoOffer = try XCTUnwrap(model.undo.history.entries.map(\.offer).first { $0.isSend })
                tasks.append(model.startUndo(of: offer))
                try await QuickReplyFixtures.waitUntil { editor.phase == .editing && editor.savedDraftID != nil }
                editor.setSubject("Second")
                let sent: Int64? = await editor.send()
                let second: Int64 = try XCTUnwrap(sent)
                let newer: UndoOffer = try XCTUnwrap(model.undo.history.entries.map(\.offer).first { $0.outboxID == second })
                if undoesSecond == true {
                    tasks.append(model.startUndo(of: newer))
                }
                hold.release()
                for task in tasks {
                    await task.value
                }
                if undoesSecond == false {
                    XCTAssertEqual(editor.phase, .sent(outboxID: second), name)
                    await model.startUndo(of: newer).value
                }
                if undoesSecond == nil {
                    XCTAssertEqual(try service.outbox(accountId: 1).map(\.id), [second], name)
                    XCTAssertEqual(try service.drafts().count, 0, name)
                    XCTAssertEqual(model.compose.pendingOpen, [], name)
                    XCTAssertEqual(editor.phase, .sent(outboxID: second), name)
                } else {
                    XCTAssertEqual(try service.outbox(accountId: 1).count, 0, name)
                    XCTAssertEqual(try service.drafts().map(\.subject), ["Second"], name)
                    XCTAssertEqual(editor.draft.subject, "Second", name)
                    XCTAssertTrue(isShown(editor, in: origin, model), name)
                }
            }
        }
    }

    /// Nothing holds the text any more when a send is taken back: the core
    /// makes the message a saved draft, which opens.
    func testWithoutItsEditorTheCoreKeepsTheText() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        var editor: ComposeModel? = try await write(in: .window, model)
        let sent: Int64 = try await send(try XCTUnwrap(editor), model)
        editor = nil
        model.compose.forget(sentAs: sent)
        XCTAssertNil(model.compose.editor(sentAs: sent))
        await model.startUndoFromBar().value
        XCTAssertEqual(try service.drafts().map(\.subject), ["First"])
        XCTAssertEqual(try service.outbox(accountId: 1).count, 0)
        XCTAssertEqual(model.compose.models.values.map(\.draft.subject), ["First"])
        XCTAssertEqual(model.compose.pendingOpen.count, 1)
        XCTAssertNil(model.notice)
    }

    /// What clears up after a scheduled message goes by the message too.
    func testAScheduledMessageLetsOnlyItsOwnEditorGo() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        let editor: ComposeModel = try await write(in: .window, model)
        _ = await editor.send(at: Date(timeIntervalSince1970: 1_900_000_000))
        await model.queuedRefreshTask?.value
        XCTAssertNil(model.compose.model(for: editor.id))
        await model.startUndoFromBar().value
        XCTAssertEqual(try service.drafts().map(\.subject), ["First"])
        XCTAssertEqual(model.compose.models.values.map(\.draft.subject), ["First"])
        XCTAssertEqual(model.compose.pendingOpen.count, 1)
    }
}
