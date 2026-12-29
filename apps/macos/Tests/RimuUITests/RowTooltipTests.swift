import AppKit
import SwiftUI
import XCTest

@testable import RimuCore
@testable import RimuUI

/// AppKit's question to a hosting view's tooltip manager: the tooltip at a
/// point. Not public; the tests are skipped where it is gone.
@objc private protocol TooltipSource {
    /// The tooltip at a point of the view.
    ///
    /// - Parameters:
    ///   - point: The point, in the view's coordinates.
    ///   - trackingRect: Receives the rectangle the tooltip stands for.
    /// - Returns: The tooltip's text, or `nil` where there is none.
    @objc(dynamicToolTipStringAtPoint:trackingRect:)
    func tooltip(at point: NSPoint, trackingRect: UnsafeMutablePointer<NSRect>) -> AnyObject?
}

/// The tooltips of an expanded message's sender row: each button has its
/// own, and the row's "Click to collapse" is on the rest of the row, not
/// in place of them.
@MainActor
final class RowTooltipTests: XCTestCase {
    /// The row's own tooltip in these tests.
    private let rowTooltip: String = "Click to collapse"
    /// The hosted row's width.
    private let width: CGFloat = 700
    /// The hosted row's height, and the window's.
    private let height: CGFloat = 60

    /// A model over a fake with message 1, which has an "Unsubscribe" link.
    ///
    /// - Returns: The model, with the link's offer loaded.
    private func makeModel() async -> AppModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@personal.example")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setUnsubscribeOffer(
            UnsubscribeOffer(
                sender: "sender1@example.com", ownAddress: "gleb@personal.example", method: .oneClick(host: "example.com"),
                senderVerified: true),
            for: 1)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero)
        await model.loadInitialState()
        await model.unsubscribe.loadOffer(for: 1)
        return model
    }

    /// A sender row with the row's click and tooltip, as an expanded message has it.
    ///
    /// - Parameters:
    ///   - model: The model.
    ///   - showsOriginal: Whether the message is shown undarkened.
    ///   - isSimplified: Whether it is shown simplified.
    ///   - tooltip: The row's own tooltip.
    /// - Returns: The row.
    private func makeRow(_ model: AppModel, showsOriginal: Bool = false, isSimplified: Bool, tooltip: String) -> some View {
        let details: MessageDetailsInfo = MessageDetailsInfo(
            from: [Person(name: "Sender 1", email: "sender1@example.com")],
            to: [Person(name: "Anna", email: "anna@example.com")], cc: [], subject: "Subject 1", attachments: [],
            mailboxId: 10)
        return MessageFromRow(
            model: model, reader: model.reader, row: FakeMailService.row(id: 1, read: true), details: details,
            showsOriginal: showsOriginal, isSimplified: isSimplified, rowTooltip: tooltip
        )
        .onRowTap(tooltip: tooltip) {}
        .frame(width: width, height: height)
    }

    /// Host a sender row in a window far outside every display.
    ///
    /// - Parameters:
    ///   - model: The model.
    ///   - isSimplified: Whether the message is shown simplified.
    ///   - tooltip: The row's own tooltip.
    /// - Returns: The window.
    private func makeWindow(_ model: AppModel, isSimplified: Bool, tooltip: String) -> NSWindow {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: makeRow(model, isSimplified: isSimplified, tooltip: tooltip))
        window.layoutIfNeeded()
        window.displayIfNeeded()
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return window
    }

    /// The tooltips met from left to right along a line of the window,
    /// every 2 points; places with none are left out and a tooltip that
    /// goes on is listed once.
    ///
    /// - Parameters:
    ///   - y: Points from the top edge.
    ///   - window: The window.
    /// - Returns: The tooltips, in order.
    private func tooltips(atY y: CGFloat, in window: NSWindow) throws -> [String] {
        let selector: Selector = NSSelectorFromString("_dynamicToolTipManager")
        guard let host: NSView = window.contentView, host.responds(to: selector),
            let manager: AnyObject = host.perform(selector)?.takeUnretainedValue(),
            manager.responds(to: #selector(TooltipSource.tooltip(at:trackingRect:)))
        else {
            throw XCTSkip("this system does not let a test ask for the tooltip at a point")
        }
        let source: TooltipSource = unsafeBitCast(manager, to: TooltipSource.self)
        var found: [String] = []
        for x in stride(from: CGFloat(1), to: width, by: 2) {
            var rect: NSRect = .zero
            let point: NSPoint = NSPoint(x: x, y: host.isFlipped ? y : height - y)
            guard let text: String = source.tooltip(at: point, trackingRect: &rect) as? String, !text.isEmpty else {
                continue
            }
            if found.last != text {
                found.append(text)
            }
        }
        return found
    }

    /// Close the window a test made.
    ///
    /// - Parameter window: The window.
    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.close()
    }

    /// Along the sender's line: the row's tooltip on the avatar, the
    /// sender, the gap and the date, then each button's own, in the
    /// buttons' order.
    func testEachButtonOfTheSenderRowHasItsOwnTooltip() async throws {
        let model: AppModel = await makeModel()
        let window: NSWindow = makeWindow(model, isSimplified: false, tooltip: rowTooltip)
        defer { close(window) }

        let found: [String] = try tooltips(atY: 22, in: window)

        XCTAssertEqual(found.first, rowTooltip, "the row's own tooltip on its left part")
        XCTAssertEqual(
            found.filter { $0 != rowTooltip },
            [BodyPaper.toggleTitle(showsOriginal: false), SimplifiedChoices.simplifyTitle, "Reply to this message", "More"])
    }

    /// The reader button of a simplified message says "Show Original".
    func testTheReaderButtonOfASimplifiedMessageSaysShowOriginal() async throws {
        let model: AppModel = await makeModel()
        let window: NSWindow = makeWindow(model, isSimplified: true, tooltip: rowTooltip)
        defer { close(window) }

        let found: [String] = try tooltips(atY: 22, in: window)

        XCTAssertEqual(
            found.filter { $0 != rowTooltip },
            [BodyPaper.toggleTitle(showsOriginal: false), SimplifiedChoices.showOriginalTitle, "Reply to this message", "More"])
    }

    /// The two buttons that stay on keep their names, as the titles under
    /// them do; VoiceOver hears from the button whether it is on.
    func testTheButtonsThatStayOnKeepTheirNames() async throws {
        let model: AppModel = await makeModel()
        for isOn in [false, true] {
            let row: some View = makeRow(model, showsOriginal: isOn, isSimplified: isOn, tooltip: rowTooltip)
            let elements: [NSObject] = try await HostedAccessibility.open(
                NSHostingView(rootView: row.environment(\.showsIconTitles, true)),
                size: CGSize(width: width, height: height), in: self)
            let buttons: [NSObject] = elements.filter { ["Show Original", "Simplify"].contains($0.spokenLabel) }
            XCTAssertEqual(buttons.compactMap(\.spokenLabel), ["Show Original", "Simplify"], "on: \(isOn)")
            XCTAssertEqual(buttons.map(\.isSpokenSelected), [isOn, isOn])
        }
    }

    /// Along the recipients' line a recipient's name has the address as its tooltip.
    func testARecipientKeepsTheAddressTooltip() async throws {
        let model: AppModel = await makeModel()
        let window: NSWindow = makeWindow(model, isSimplified: false, tooltip: rowTooltip)
        defer { close(window) }

        let found: [String] = try tooltips(atY: 38, in: window)

        XCTAssertTrue(found.contains("anna@example.com"), "\(found)")
    }

    /// Where a person's details show on hover, the names have no tooltips: they would cover each other.
    func testNamesWithDetailsHaveNoTooltip() async throws {
        let model: AppModel = await makeModel()
        let window: NSWindow = makeWindow(model, isSimplified: false, tooltip: rowTooltip)
        defer { close(window) }
        window.contentView = NSHostingView(
            rootView: makeRow(model, isSimplified: false, tooltip: rowTooltip)
                .environment(\.contactLookup, model.contacts))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertFalse(try tooltips(atY: 38, in: window).contains("anna@example.com"))
    }

    /// A row that cannot collapse has no tooltip of its own, and its buttons keep theirs.
    func testARowThatCannotCollapseHasOnlyItsButtonsTooltips() async throws {
        let model: AppModel = await makeModel()
        let window: NSWindow = makeWindow(model, isSimplified: false, tooltip: "")
        defer { close(window) }

        let found: [String] = try tooltips(atY: 22, in: window)

        XCTAssertEqual(
            found, [BodyPaper.toggleTitle(showsOriginal: false), SimplifiedChoices.simplifyTitle, "Reply to this message", "More"])
    }
}
