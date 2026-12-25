import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The same table with the program ending: at every state the store was in,
/// before and after each call of the core, also of those that failed.
extension RemovalTableTests {
    /// What the user does with the window after the next start.
    private enum Ending: CaseIterable {
        /// Chooses an account and closes the window.
        case saves
        /// Chooses an account and sends.
        case sends
        /// Throws the draft away.
        case throwsAway
        /// Chooses the other account, removes that too and lets the draft go with it.
        case removesTheNextWithIt
        /// Removes the other account while the draft has none.
        case removesTheNext
    }

    /// The message is in one place in every state from the first it is in,
    /// and the next start opens what has no account, once.
    func testTheAppEndsAtAnyCall() async throws {
        var endings: [Ending] = []
        for route in Route.allCases {
            for point in Point.allCases {
                for fails in [false, true] {
                    let rig: Rig = try await run(route, point, fails: fails)
                    if route == .savedDraft, point == .beforeIt {
                        // Deleted with the account, as confirmed.
                        XCTAssertEqual(rig.service.notedStates.last?.messages.count, 0)
                        continue
                    }
                    var wasStored: Bool = false
                    var tried: Set<String> = []
                    for (index, state) in rig.service.notedStates.enumerated() {
                        let name: String = "\(route.rawValue), \(point.rawValue), \(fails ? "fails" : "works"), call \(index)"
                        let copies: [DraftInfo] = state.messages.filter { $0.markdown.contains(route.text) }
                        XCTAssertLessThanOrEqual(copies.count, 1, name)
                        XCTAssertTrue(!wasStored || copies.count == 1, name)
                        XCTAssertTrue(copies.allSatisfy { $0.attachments.map(\.filename) == ["notes.txt"] }, name)
                        wasStored = wasStored || !copies.isEmpty
                        guard let left = state.leftTexts.first, tried.insert(left).inserted else {
                            continue
                        }
                        if endings.isEmpty {
                            endings = Ending.allCases
                        }
                        try await start(from: state, text: route.text, endings.removeFirst(), name)
                    }
                }
            }
        }
    }

    /// Start the app on a store in which one draft has no account.
    ///
    /// - Parameters:
    ///   - state: The store.
    ///   - text: What the draft says.
    ///   - ending: What the user does then.
    ///   - name: The case, for failures.
    private func start(from state: FakeMailService.StoredState, text: String, _ ending: Ending, _ name: String) async throws {
        let name: String = "\(name), \(ending)"
        let service: FakeMailService = .restarted(from: state)
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(service)
        await model.loadInitialState()
        XCTAssertEqual(model.compose.models.count, 1, name)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first, name)
        XCTAssertEqual(model.compose.takePendingOpen(), [editor.id], name)
        XCTAssertTrue(editor.draft.markdown.contains(text), name)
        XCTAssertEqual(editor.draft.attachments.map(\.filename), ["notes.txt"], name)
        XCTAssertNil(editor.currentFrom, name)
        XCTAssertNil(editor.saveError, name)
        // What is typed in it is kept too, so quitting loses nothing and asks nothing.
        editor.setMarkdown(editor.draft.markdown + "\n\nAnd later")
        let quit: QuitPreparation = await model.prepareForQuit(timeout: .seconds(5))
        XCTAssertEqual(quit, .saved, name)
        let kept: [LeftDraft] = try service.leftDrafts()
        XCTAssertEqual(kept.map(\.draft.markdown), [editor.draft.markdown], name)
        XCTAssertEqual(try service.drafts().count, 0, name)
        var expected: (left: Int, saved: Int, queued: Int) = (0, 0, 0)
        switch ending {
        case .saves:
            editor.chooseFrom(accountID: 2, email: "personal@example.com")
            await model.compose.closeWindow(editor)
            let saved: DraftInfo? = try service.drafts().first.flatMap { service.savedDraft($0.id) }
            XCTAssertEqual(saved?.markdown, kept.first?.draft.markdown, name)
            XCTAssertEqual(saved?.attachments.map(\.filename), ["notes.txt"], name)
            expected.saved = 1
        case .sends:
            editor.chooseFrom(accountID: 2, email: "personal@example.com")
            let sent: Int64? = await editor.send()
            XCTAssertNotNil(sent, "\(name): \(editor.sendError ?? "")")
            expected.queued = 1
        case .throwsAway:
            await editor.discard()
            XCTAssertTrue(editor.isDiscarded, name)
        case .removesTheNextWithIt:
            editor.chooseFrom(accountID: 2, email: "personal@example.com")
            model.askToRemove(2)
            XCTAssertNotNil(model.settings.removalRequest?.draftsText, name)
            service.noteStates()
            let outcome: RemovalOutcome = await model.confirmRemoval()
            XCTAssertEqual(outcome, .removedLast, name)
            XCTAssertTrue(service.notedStates.last?.messages.isEmpty ?? false, name)
            XCTAssertTrue(model.compose.models.isEmpty, name)
        case .removesTheNext:
            model.askToRemove(2)
            let outcome: RemovalOutcome = await model.confirmRemoval()
            XCTAssertEqual(outcome, .removedLast, name)
            XCTAssertEqual(model.compose.models.values.map(\.id), [editor.id], name)
            XCTAssertNil(editor.currentFrom, name)
            expected.left = 1
        }
        XCTAssertEqual(try service.leftDrafts().count, expected.left, name)
        XCTAssertEqual(try service.drafts().count, expected.saved, name)
        XCTAssertEqual(try service.waitingOutbox().count, expected.queued, name)
    }

    /// A window that is emptied and closed takes the kept draft with it.
    func testAnEmptiedDraftIsForgotten() async throws {
        let rig: Rig = try await run(.send, .afterIt, fails: false)
        let editor: ComposeModel = try XCTUnwrap(rig.model.compose.models.values.first)
        XCTAssertEqual(try rig.service.leftDrafts().count, 1)
        editor.draft = ComposeDraft(accountID: editor.draft.accountID, to: "", subject: "", markdown: "")
        await rig.model.compose.closeWindow(editor)
        XCTAssertEqual(try rig.service.leftDrafts().count, 0)
        XCTAssertTrue(rig.model.compose.models.isEmpty)
    }
}
