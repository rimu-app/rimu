import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The mouse on the recipients of a compose window and of the quick reply:
/// events sent to a window with the real views.
@MainActor
final class RecipientMouseTests: XCTestCase {
    /// The windows a test opened.
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        TextMenuPanel.shared.close()
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows = []
    }

    /// A draft with Anna, Tom and Mira in To.
    ///
    /// - Returns: The compose model.
    private func makeModel() throws -> ComposeModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        var draft: ComposeDraft = ComposeDraft(accountID: 1)
        draft.to = "anna@example.org, tom@example.org, mira@example.org, "
        return ComposeModel(draft: draft, accounts: try service.accounts(), initialFocus: .to, service: service)
    }

    /// Host a view in a window far outside every display.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - size: The window's size.
    /// - Returns: The window.
    private func host(_ view: some View, size: CGSize) async throws -> NSWindow {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        windows.append(window)
        try await settle()
        return window
    }

    /// Let SwiftUI lay out and report frames.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(150))
    }

    /// The mouse layers of the recipients in a window, in reading order.
    ///
    /// - Parameter window: The window.
    /// - Returns: The layers.
    private func recipients(in window: NSWindow) throws -> [RecipientMouseView] {
        /// The layers in a view.
        func layers(_ view: NSView) -> [RecipientMouseView] {
            (view as? RecipientMouseView).map { [$0] } ?? view.subviews.flatMap(layers)
        }
        let content: NSView = try XCTUnwrap(window.contentView)
        return layers(content).sorted {
            let one: CGRect = $0.convert($0.bounds, to: nil)
            let other: CGRect = $1.convert($1.bounds, to: nil)
            return abs(one.midY - other.midY) > 8 ? one.midY > other.midY : one.minX < other.minX
        }
    }

    /// Send a mouse event to a window.
    ///
    /// - Parameters:
    ///   - type: The kind.
    ///   - point: Where, in the window from the bottom left.
    ///   - window: The window.
    ///   - modifiers: The modifier keys held.
    private func send(
        _ type: NSEvent.EventType, at point: CGPoint, to window: NSWindow, modifiers: NSEvent.ModifierFlags = []
    ) throws {
        let event: NSEvent = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        window.sendEvent(event)
    }

    /// The middle of a view, in its window.
    ///
    /// - Parameter view: The view.
    /// - Returns: The point.
    private func middle(_ view: NSView) -> CGPoint {
        let frame: CGRect = view.convert(view.bounds, to: nil)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Clicks select, with ⌘ more than one.
    func testClicks() async throws {
        let model: ComposeModel = try makeModel()
        let window: NSWindow = try await host(
            ComposeWindow(model: model, center: ComposeCenter()), size: CGSize(width: 760, height: 480))
        let views: [RecipientMouseView] = try recipients(in: window)
        XCTAssertEqual(views.count, 3)
        for (view, modifiers) in [(views[0], NSEvent.ModifierFlags()), (views[2], .command)] {
            try send(.leftMouseDown, at: middle(view), to: window, modifiers: modifiers)
            try send(.leftMouseUp, at: middle(view), to: window, modifiers: modifiers)
        }
        try await settle()
        XCTAssertEqual(model.selectedRecipients(in: .to), [0, 2])
        XCTAssertFalse(views[0].mouseDownCanMoveWindow)
    }

    /// Dragging a recipient of the full editor opens Cc and Bcc; dropped on
    /// the Bcc row it moves there, and Cc closes again.
    func testDragInTheFullEditor() async throws {
        let model: ComposeModel = try makeModel()
        let window: NSWindow = try await host(
            ComposeWindow(model: model, center: ComposeCenter()), size: CGSize(width: 760, height: 480))
        let start: CGPoint = middle(try recipients(in: window)[1])
        try send(.leftMouseDown, at: start, to: window)
        try send(.leftMouseDragged, at: CGPoint(x: start.x + 2, y: start.y), to: window)
        XCTAssertNil(model.recipientDrag, "a shaking hand does not drag")
        try send(.leftMouseDragged, at: CGPoint(x: start.x + 6, y: start.y), to: window)
        XCTAssertEqual(model.recipientDrag?.chips.map(\.label), ["tom@example.org"])
        try await settle()

        // The rows are 39 high: Cc is one under To, Bcc two.
        try send(.leftMouseDragged, at: CGPoint(x: start.x, y: start.y - 39), to: window)
        XCTAssertEqual(model.recipientDrag?.target, .cc)
        try send(.leftMouseDragged, at: CGPoint(x: start.x + 200, y: start.y - 78), to: window)
        XCTAssertEqual(model.recipientDrag?.target, .bcc)
        try send(.leftMouseUp, at: CGPoint(x: start.x + 200, y: start.y - 78), to: window)
        try await settle()
        XCTAssertEqual(model.chips(in: .to).map(\.entry), ["anna@example.org", "mira@example.org"])
        XCTAssertEqual(model.chips(in: .bcc).map(\.entry), ["tom@example.org"])
        XCTAssertFalse(model.showsCc)
        XCTAssertEqual(try recipients(in: window).count, 3)
    }

    /// Where the button is let go of decides, not where the pointer was last
    /// seen moving: outside the fields nothing moves.
    func testTheReleaseDecidesWhereADragEnds() async throws {
        let model: ComposeModel = try makeModel()
        model.moveRecipients(at: [1], from: .to, to: .bcc)
        model.clearRecipientSelection()
        let window: NSWindow = try await host(
            ComposeWindow(model: model, center: ComposeCenter()), size: CGSize(width: 760, height: 480))
        let inTo: CGPoint = middle(try recipients(in: window)[0])

        /// Drag Tom from Bcc over a point and let go at another one.
        func drag(over last: CGPoint, releaseAt end: CGPoint) async throws {
            let start: CGPoint = middle(try recipients(in: window)[2])
            try send(.leftMouseDown, at: start, to: window)
            try send(.leftMouseDragged, at: CGPoint(x: start.x + 6, y: start.y), to: window)
            try await settle()
            try send(.leftMouseDragged, at: last, to: window)
            XCTAssertNotNil(model.recipientDrag?.target)
            try send(.leftMouseUp, at: end, to: window)
            XCTAssertNil(model.recipientDrag)
            try await settle()
        }

        let draft: ComposeDraft = model.draft
        try await drag(over: inTo, releaseAt: CGPoint(x: 315, y: 15))
        XCTAssertEqual(model.chips(in: .to).map(\.entry), ["anna@example.org", "mira@example.org"])
        XCTAssertEqual(model.chips(in: .bcc).map(\.entry), ["tom@example.org"])
        XCTAssertEqual(model.draft, draft)

        try await drag(over: inTo, releaseAt: CGPoint(x: inTo.x, y: inTo.y - 39))
        XCTAssertEqual(model.chips(in: .to).map(\.entry), ["anna@example.org", "mira@example.org"])
        XCTAssertEqual(model.chips(in: .cc).map(\.entry), ["tom@example.org"])
    }

    /// A window that closes during a drag leaves the draft as it was.
    func testTheWindowClosesDuringADrag() async throws {
        let model: ComposeModel = try makeModel()
        let window: NSWindow = try await host(
            ComposeWindow(model: model, center: ComposeCenter()), size: CGSize(width: 760, height: 480))
        let start: CGPoint = middle(try recipients(in: window)[1])
        try send(.leftMouseDown, at: start, to: window)
        try send(.leftMouseDragged, at: CGPoint(x: start.x + 6, y: start.y), to: window)
        XCTAssertNotNil(model.recipientDrag)
        window.contentView = nil
        XCTAssertNil(model.recipientDrag)
        XCTAssertEqual(model.chips(in: .to).count, 3)
    }

    /// In the quick reply a recipient drops in the place that Cc gets while dragging.
    func testDragInTheQuickReply() async throws {
        let app: AppModel = await QuickReplyFixtures.makeModel(QuickReplyFixtures.makeService())
        await app.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(app.reader.quickReply)
        quick.openAddressInput(.to)
        quick.compose.typeAddress("anna@example.org", in: .to)
        let window: NSWindow = try await host(
            QuickReplyRecipientsRow(model: app, quick: quick).frame(maxHeight: .infinity, alignment: .top),
            size: CGSize(width: 760, height: 120))
        let first: RecipientMouseView = try XCTUnwrap(try recipients(in: window).first)
        let start: CGPoint = middle(first)
        try send(.leftMouseDown, at: start, to: window)
        try send(.leftMouseDragged, at: CGPoint(x: start.x + 6, y: start.y), to: window)
        XCTAssertNil(quick.addressInput, "the input closes")
        XCTAssertEqual(quick.compose.chips(in: .to).count, 2, "with what was typed in it")
        XCTAssertTrue(app.suspendsWindowShortcuts, "keys act on nothing meanwhile")
        try await settle()
        let slot: CGRect = try XCTUnwrap(quick.compose.recipientZones.frame(of: .slot(.cc)))
        XCTAssertEqual(slot.size, CGSize(width: 60, height: 22))
        let place: CGPoint = CGPoint(x: slot.midX, y: 120 - slot.midY)
        try send(.leftMouseDragged, at: place, to: window)
        try await settle()
        XCTAssertEqual(quick.compose.recipientZones.frame(of: .slot(.cc))?.size, CGSize(width: 130, height: 30))
        try send(.leftMouseUp, at: place, to: window)
        XCTAssertEqual(quick.compose.chips(in: .to).map(\.entry), ["anna@example.org"])
        XCTAssertEqual(quick.compose.chips(in: .cc).map(\.entry), ["sender1@example.com"])
        XCTAssertFalse(app.suspendsWindowShortcuts)
    }

    /// A right click selects the recipient and opens the menu at the pointer; its lines act.
    func testRightClickMenu() async throws {
        let model: ComposeModel = try makeModel()
        let window: NSWindow = try await host(
            ComposeWindow(model: model, center: ComposeCenter()), size: CGSize(width: 760, height: 480))
        let view: RecipientMouseView = try recipients(in: window)[1]
        try send(.rightMouseDown, at: middle(view), to: window)
        XCTAssertEqual(model.selectedRecipients(in: .to), [1])
        let menu: TextMenuPanel.Menu = try XCTUnwrap(TextMenuPanel.shared.menu)
        XCTAssertEqual(menu.rows.map(\.title), ["Move to Cc", "Move to Bcc", "", "Copy Address", "Remove"])
        XCTAssertEqual(menu.rows.map(\.key), ["⌥ ↓", nil, nil, "⌘ C", "⌫"])
        let corner: CGPoint = window.convertPoint(toScreen: middle(view))
        let card: CGRect = try XCTUnwrap(TextMenuPanel.shared.cardFrame)
        XCTAssertEqual(card.minX, corner.x, accuracy: 0.5)
        XCTAssertEqual(card.maxY, corner.y, accuracy: 0.5)
        TextMenuPanel.shared.choose(menu.rows[1].id)
        XCTAssertNil(TextMenuPanel.shared.menu)
        XCTAssertEqual(model.chips(in: .bcc).map(\.entry), ["tom@example.org"])
        XCTAssertEqual(model.selectedRecipients(in: .bcc), [0])
    }

    /// The menu is for the recipients it was opened on: once others are
    /// selected it closes, and a line chosen before that does nothing.
    func testTheMenuActsOnlyOnWhatItWasOpenedFor() async throws {
        let model: ComposeModel = try makeModel()
        model.moveRecipients(at: [0, 1], from: .to, to: .bcc)
        model.clearRecipientSelection()
        let window: NSWindow = try await host(
            ComposeWindow(model: model, center: ComposeCenter()), size: CGSize(width: 760, height: 480))
        let left: RecipientKeyPress = RecipientKeyPress(key: .previous(extending: false), caretAtStart: true)
        for waits in [false, true] {
            try send(.rightMouseDown, at: middle(try recipients(in: window)[2]), to: window)
            try await settle()
            XCTAssertEqual(model.selectedRecipients(in: .bcc), [1])
            let menu: TextMenuPanel.Menu = try XCTUnwrap(TextMenuPanel.shared.menu, "it stays open for the same ones")
            XCTAssertEqual(menu.rows.first?.title, "Move to To")
            XCTAssertEqual(model.handleRecipientKey(left, typingIn: .bcc), .handled)
            if waits {
                try await settle()
                XCTAssertNil(TextMenuPanel.shared.menu)
            } else {
                TextMenuPanel.shared.choose(menu.rows[0].id)
            }
            XCTAssertEqual(model.chips(in: .to).map(\.entry), ["mira@example.org"])
            XCTAssertEqual(model.chips(in: .bcc).map(\.entry), ["anna@example.org", "tom@example.org"])
            model.clearRecipientSelection()
        }
    }

    /// The remove button keeps its clicks.
    func testTheRemoveButtonIsLeftOut() {
        let view: RecipientMouseView = RecipientMouseView(frame: NSRect(x: 10, y: 10, width: 100, height: 22))
        let superview: NSView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        superview.addSubview(view)
        XCTAssertTrue(view.hitTest(NSPoint(x: 100, y: 20)) === view)
        view.buttonWidth = 24
        XCTAssertNil(view.hitTest(NSPoint(x: 100, y: 20)))
        XCTAssertTrue(view.hitTest(NSPoint(x: 80, y: 20)) === view)
        XCTAssertNil(view.hitTest(NSPoint(x: 5, y: 20)))
    }
}
