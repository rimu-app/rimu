import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Reordering in Settings › Rules over the fake core: Move Up and Move
/// Down, the menu, a drag, failures with Retry, and undoing a removal after
/// a move; then the same with real clicks on the list.
@MainActor
final class RuleReorderFlowTests: XCTestCase {
    /// A refused save.
    private struct Refused: Error {}

    /// A model with the rules A, B and C in account 1 and D in account 2, ids 1 to 4.
    ///
    /// - Returns: The fake and the model, the rules read.
    private func makeApp() async throws -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "work@example.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "home@example.com", displayName: "Personal")
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        for (name, account) in [("A", 1), ("B", 1), ("C", 1), ("D", 2)] as [(String, Int64)] {
            _ = try service.createRule(
                draft: RuleDraftInfo(
                    accountId: account, name: name, enabled: true, mode: .all,
                    conditions: [RuleConditionInfo(field: .from, test: .contains, text: "example.com")],
                    actions: [RuleActionInfo(kind: .skipInbox, mailboxId: nil)]))
        }
        await model.rules.load()
        return (service, model)
    }

    /// The names in the list.
    private func shown(_ model: AppModel) -> String {
        model.ruleRows.map(\.rule.name).joined()
    }

    /// The names in the store.
    private func stored(_ service: FakeMailService) -> String {
        service.ruleStore.all.map(\.name).joined()
    }

    /// A move shows at once, is saved off the main thread and leaves other accounts alone.
    func testMovingARule() async throws {
        let (service, model) = try await makeApp()
        let before: Int = service.ruleStore.mainThreadCalls
        let save: Task<Void, Never> = model.startMovingRule(1, by: .down)
        XCTAssertEqual(shown(model), "BACD", "before it is saved")
        await save.value
        XCTAssertEqual(stored(service), "BACD")
        XCTAssertEqual(shown(model), "BACD")
        await model.startMovingRule(3, to: 0).value
        XCTAssertEqual(stored(service), "CBAD")
        XCTAssertEqual(service.ruleStore.mainThreadCalls, before)
        XCTAssertNil(model.errorToast)
    }

    /// Moves made faster than they are saved all count, in their order.
    func testQuickMoves() async throws {
        let (service, model) = try await makeApp()
        model.startMovingRule(1, by: .down)
        model.startMovingRule(1, by: .down)
        await model.startMovingRule(2, by: .down).value
        XCTAssertEqual(shown(model), "CBAD")
        XCTAssertEqual(stored(service), "CBAD")
    }

    /// The ends of an account's rules cannot be passed, and an only rule cannot move.
    func testMovesAtTheEnds() async throws {
        let (service, model) = try await makeApp()
        XCTAssertEqual(model.rules.moves(for: 1), [.down])
        XCTAssertEqual(model.rules.moves(for: 2), [.up, .down])
        XCTAssertEqual(model.rules.moves(for: 3), [.up])
        XCTAssertEqual(model.rules.moves(for: 4), [])
        await model.startMovingRule(1, by: .up).value
        await model.startMovingRule(4, by: .up).value
        XCTAssertEqual(stored(service), "ABCD")
        XCTAssertEqual(service.ruleStore.reorders, 0, "nothing to save")
    }

    /// A refused move goes back and offers Retry, which moves it.
    func testFailureAndRetry() async throws {
        let (service, model) = try await makeApp()
        service.ruleStore.failReorder(with: Refused())
        await model.startMovingRule(1, by: .down).value
        XCTAssertEqual(shown(model), "ABCD")
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        service.ruleStore.failReorder(with: nil)
        let retry: @MainActor () async -> Void = try XCTUnwrap(model.errorRetry)
        model.clearErrorToast()
        await retry()
        XCTAssertEqual(shown(model), "BACD")
        XCTAssertEqual(stored(service), "BACD")
        XCTAssertNil(model.errorToast)
    }

    /// A refused move goes back even when the list cannot be read again.
    func testFailureWithoutReading() async throws {
        let (service, model) = try await makeApp()
        service.ruleStore.failReorder(with: Refused())
        service.failReads(of: ["rules"], with: Refused())
        await model.startMovingRule(1, by: .down).value
        XCTAssertEqual(shown(model), "ABCD")
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
    }

    /// A rule removed before others were moved comes back without undoing the moves.
    func testUndoOfARemovalKeepsLaterMoves() async throws {
        let (service, model) = try await makeApp()
        await model.removeRule(2)
        let offer: UndoOffer = try XCTUnwrap(model.undo.offer)
        guard case .ruleRemoved(let removed) = offer.kind else {
            return XCTFail("no removal to undo")
        }
        await model.startMovingRule(3, by: .up).value
        XCTAssertEqual(stored(service), "CAD")
        let isBack: Bool = await model.restoreRule(removed)
        XCTAssertTrue(isBack)
        XCTAssertEqual(stored(service), "CABD")
    }

    /// The menu highlights and chooses only what the rule can do.
    func testMenu() async throws {
        let (service, model) = try await makeApp()
        model.rules.openMenu(for: 1, at: CGPoint(x: 300, y: 150))
        model.rules.highlightMenu(.up)
        XCTAssertNil(model.rules.menu?.highlighted, "the first rule cannot move up")
        model.rules.moveMenuHighlight(by: -1)
        XCTAssertEqual(model.rules.menu?.highlighted, .down)
        await model.chooseRuleMenu(.up).value
        XCTAssertNotNil(model.rules.menu, "a disabled item does nothing")
        await model.chooseRuleMenu(model.rules.menu?.highlighted).value
        XCTAssertNil(model.rules.menu)
        XCTAssertEqual(stored(service), "BACD")

        model.rules.openMenu(for: 1, at: .zero)
        model.rules.moveMenuHighlight(by: 1)
        XCTAssertEqual(model.rules.menu?.highlighted, .up)
        model.rules.moveMenuHighlight(by: 1)
        XCTAssertEqual(model.rules.menu?.highlighted, .down)
        model.rules.closeMenu()
        model.rules.openMenu(for: 4, at: .zero)
        model.rules.moveMenuHighlight(by: 1)
        XCTAssertNil(model.rules.menu?.highlighted, "an only rule has nothing to choose")
    }

    /// Dropping saves the place; an only rule is not lifted; letting go without a drop changes nothing.
    func testDrag() async throws {
        let (service, model) = try await makeApp()
        model.rules.dragRule(4, by: 60, rowHeight: 54)
        XCTAssertNil(model.rules.drag)
        model.rules.dragRule(1, by: 60, rowHeight: 54)
        XCTAssertEqual([1, 2, 3, 4].map(model.rules.shift(of:)), [1, -1, 0, 0])
        model.rules.cancelDrag()
        XCTAssertEqual(shown(model), "ABCD")
        model.rules.dragRule(1, by: 500, rowHeight: 54)
        let save: Task<Void, Never> = model.dropRule()
        XCTAssertNil(model.rules.drag)
        XCTAssertEqual(shown(model), "BCAD")
        await save.value
        XCTAssertEqual(stored(service), "BCAD")
    }

    // MARK: With the pointer

    /// The list in a window far outside every display.
    ///
    /// - Parameter model: The window model.
    /// - Returns: The window, 616 × 300, the list at its top.
    private func makeWindow(_ model: AppModel) -> NSWindow {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 616, height: 300), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: RuleList(model: model, rules: model.rules).frame(width: 616, height: 300, alignment: .top))
        window.layoutIfNeeded()
        window.displayIfNeeded()
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return window
    }

    /// Send a mouse event to the window through the app, so event monitors see it too.
    ///
    /// - Parameters:
    ///   - type: The event.
    ///   - x: Points from the left edge.
    ///   - y: Points from the top edge.
    ///   - clicks: The click count.
    ///   - window: The window.
    private func send(_ type: NSEvent.EventType, x: CGFloat = 200, y: CGFloat, clicks: Int = 1, to window: NSWindow) throws {
        let event: NSEvent = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: 300 - y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1))
        NSApplication.shared.sendEvent(event)
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    }

    /// Dragging the first row over the second lifts it, makes room and moves it.
    func testDraggingWithThePointer() async throws {
        let (service, model) = try await makeApp()
        let window: NSWindow = makeWindow(model)
        defer { window.close() }
        try send(.leftMouseDown, y: 30, to: window)
        for y in [36, 50, 70, 88] as [CGFloat] {
            try send(.leftMouseDragged, y: y, to: window)
        }
        XCTAssertEqual(model.rules.drag?.ruleID, 1)
        XCTAssertEqual(model.rules.drag?.offset ?? 0, 58, accuracy: 0.5)
        XCTAssertEqual(model.rules.drag?.place, 1)
        try send(.leftMouseUp, y: 88, to: window)
        XCTAssertNil(model.rules.drag)
        XCTAssertEqual(shown(model), "BACD")
        for _ in 0..<200 where stored(service) != "BACD" {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(stored(service), "BACD")
    }

    /// Esc during a drag puts the row back, and moving on does not lift it again.
    func testEscapeDuringADrag() async throws {
        let (service, model) = try await makeApp()
        let window: NSWindow = makeWindow(model)
        defer { window.close() }
        try send(.leftMouseDown, y: 30, to: window)
        try send(.leftMouseDragged, y: 60, to: window)
        try send(.leftMouseDragged, y: 90, to: window)
        XCTAssertNotNil(model.rules.drag)
        let escape: NSEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53))
        NSApplication.shared.sendEvent(escape)
        XCTAssertNil(model.rules.drag)
        try send(.leftMouseDragged, y: 100, to: window)
        XCTAssertNil(model.rules.drag)
        try send(.leftMouseUp, y: 100, to: window)
        XCTAssertEqual(shown(model), "ABCD")
        XCTAssertEqual(service.ruleStore.reorders, 0)

        try send(.leftMouseDown, y: 30, to: window)
        try send(.leftMouseDragged, y: 60, to: window)
        try send(.leftMouseDragged, y: 90, to: window)
        XCTAssertNotNil(model.rules.drag, "the next drag works")
        try send(.leftMouseUp, y: 90, to: window)
    }

    /// A right-click opens the row's menu at the click; a click on the
    /// toggle still switches the rule and a double-click still edits it.
    func testClicks() async throws {
        let (service, model) = try await makeApp()
        let window: NSWindow = makeWindow(model)
        defer { window.close() }
        try send(.leftMouseDown, x: 586, y: 28, to: window)
        try send(.leftMouseUp, x: 586, y: 28, to: window)
        for _ in 0..<200 where service.ruleStore.all[0].enabled {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(service.ruleStore.all[0].enabled)
        try send(.rightMouseDown, y: 90, to: window)
        XCTAssertEqual(model.rules.menu?.ruleID, 2)
        XCTAssertEqual(model.rules.menu?.point, CGPoint(x: 200, y: 90))
        try send(.rightMouseDown, y: 290, to: window)
        XCTAssertNil(model.rules.menu, "a right-click elsewhere closes it")
        for clicks in [1, 2] {
            try send(.leftMouseDown, y: 30, clicks: clicks, to: window)
            try send(.leftMouseUp, y: 30, clicks: clicks, to: window)
        }
        XCTAssertNotNil(model.rules.editor)
    }
}
