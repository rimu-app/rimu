import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The compose window at its smallest, 640 by 420, with a long sender and
/// many recipients: nothing is cut off and nothing lies over anything else.
@MainActor
final class ComposeSmallWindowTests: XCTestCase {
    /// The smallest window.
    private static let size: CGSize = CGSize(width: 640, height: 420)
    /// Ten recipients, all with keys.
    private static let ten: [String] = (1...10).map { "bo\($0)@example.test" }

    override func tearDown() async throws {
        OutgoingEncryptionSnapshotSample.showsKeys = false
    }

    /// An encrypted draft over a fake core.
    ///
    /// - Parameters:
    ///   - sender: The sender's name.
    ///   - email: The sender's address.
    ///   - to: The recipients, all with keys.
    /// - Returns: The draft.
    private func makeModel(
        sender: String = "", email: String = "me@example.test", to: [String] = ["bo1@example.test"]
    ) async throws -> ComposeModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: email, displayName: sender)
        service.addAccount(id: 2, email: "other@example.test")
        service.outgoingEncryptionStore.setSender(email, .pgp)
        for (index, address) in to.enumerated() {
            let fingerprint: String = String(format: "41C7D0B39E158F2A41C7D0B39E158F2A41C7D0%02d", index)
            service.outgoingEncryptionStore.setKey(
                address, .pgp(fingerprint: fingerprint, origin: .senderMail, since: 1_794_441_600, isNew: false))
        }
        var draft: ComposeDraft = ComposeDraft(accountID: 1, to: to.map { $0 + ", " }.joined(), subject: "Plan")
        draft.markdown = "Hello."
        let model: ComposeModel = ComposeModel(
            draft: draft, accounts: try service.accounts(), initialFocus: .to, service: service,
            autosaveDelay: .seconds(3600))
        await model.encryption.task?.value
        await model.toggleEncryption()
        await model.encryption.task?.value
        XCTAssertEqual(model.encryptionLock, .closed)
        return model
    }

    /// Show a draft in a compose window with its accessibility tree built.
    ///
    /// - Parameters:
    ///   - model: The draft.
    ///   - size: The window's size.
    /// - Returns: The window's content.
    private func open(_ model: ComposeModel, size: CGSize = ComposeSmallWindowTests.size) async throws -> NSView {
        let view: NSView = NSHostingView(rootView: ComposeWindow(model: model, center: ComposeCenter()))
        _ = try await HostedAccessibility.open(view, size: size, in: self)
        try await settle()
        return view
    }

    /// Show a draft in a compose window that takes the mouse, as one in front does.
    ///
    /// - Parameter model: The draft.
    /// - Returns: The window's content.
    private func openForMouse(_ model: ComposeModel) async throws -> NSView {
        let view: NSView = NSHostingView(rootView: ComposeWindow(model: model, center: ComposeCenter()))
        let window: NSWindow = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: Self.size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        addTeardownBlock { @MainActor in window.close() }
        try await settle()
        return view
    }

    /// Let SwiftUI lay out, scroll and report frames.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(250))
    }

    /// Wait until the rows know which line is being typed in and had time to
    /// scroll to it. On a busy Mac both can take longer than `settle()`.
    ///
    /// - Parameters:
    ///   - field: The field of the line.
    ///   - model: The draft.
    ///   - view: The window's content.
    ///   - input: The line's place among the inputs.
    private func waitForLine(_ field: AddressField, of model: ComposeModel, in view: NSView, input: Int) async throws {
        let reason: AnyHashable = AnyHashable(model.addresses(field))
        /// Whether the rows follow the line, and all of it shows.
        func isShown() -> Bool {
            let line: (view: NSTextField, shown: CGRect) = inputs(in: view)[input]
            return views(ScrollIntoViewView.self, in: view).contains { $0.view.reason == reason }
                && abs(line.shown.height - line.view.frame.height) <= 0.5
        }
        try await settle()
        for _ in 0..<40 where !isShown() {
            try await settle()
        }
    }

    /// Wait until the rows rest, and a recipient takes a press in its middle.
    /// On a busy Mac they still scroll to the line being typed after `settle()`.
    ///
    /// - Parameter view: The window's content.
    /// - Returns: What shows of the first such recipient, from the top left.
    private func restingChip(in view: NSView) async throws -> CGRect {
        /// The first recipient in full that the mouse reaches.
        func reachable() -> CGRect? {
            views(RecipientMouseView.self, in: view).first { chip in
                let middle: CGPoint = CGPoint(x: chip.shown.midX, y: view.bounds.height - chip.shown.midY)
                return chip.shown.height > 20 && view.hitTest(view.superview?.convert(middle, from: nil) ?? middle) === chip.view
            }?.shown
        }
        var last: CGRect? = reachable()
        for _ in 0..<40 {
            try await settle()
            let now: CGRect? = reachable()
            if let now, now == last {
                return now
            }
            last = now
        }
        return try XCTUnwrap(last, "no recipient takes the mouse")
    }

    /// The frame of an element, from the top left of the window's content.
    ///
    /// - Parameters:
    ///   - label: What VoiceOver calls it.
    ///   - role: Its role; `nil` for any.
    ///   - view: The window's content.
    /// - Returns: The frame.
    private func frame(of label: String, role: NSAccessibility.Role? = nil, in view: NSView) throws -> CGRect {
        let element: NSObject = try XCTUnwrap(element(label, role: role, in: view), label)
        let screen: CGRect = (element as AnyObject).accessibilityFrame?() ?? .null
        let window: CGRect = try XCTUnwrap(view.window).convertFromScreen(screen)
        return CGRect(x: window.minX, y: view.bounds.height - window.maxY, width: window.width, height: window.height)
    }

    /// An element of the window.
    ///
    /// - Parameters:
    ///   - label: What VoiceOver calls it.
    ///   - role: Its role; `nil` for any.
    ///   - view: The window's content.
    /// - Returns: The first one.
    private func element(_ label: String, role: NSAccessibility.Role? = nil, in view: NSView) -> NSObject? {
        HostedAccessibility.elements(under: view).first {
            $0.spokenLabel == label && (role == nil || $0.spokenRole == role)
        }
    }

    /// The views of a kind in the window, with what shows of each, from the top left.
    ///
    /// - Parameters:
    ///   - kind: The kind.
    ///   - view: The window's content.
    /// - Returns: The views, in the order of the window.
    private func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [(view: Kind, shown: CGRect)] {
        /// The views in a view.
        func all(_ parent: NSView) -> [Kind] {
            (parent as? Kind).map { [$0] } ?? parent.subviews.flatMap(all)
        }
        return all(view).map { found in
            let frame: CGRect = found.convert(found.visibleRect.intersection(found.bounds), to: nil)
            return (found, CGRect(x: frame.minX, y: view.bounds.height - frame.maxY, width: frame.width, height: frame.height))
        }
    }

    /// The editable text fields: the addresses, then the subject.
    ///
    /// - Parameter view: The window's content.
    /// - Returns: The fields, with what shows of each.
    private func inputs(in view: NSView) -> [(view: NSTextField, shown: CGRect)] {
        views(NSTextField.self, in: view).filter { $0.view.isEditable }
    }

    /// The scroll view around the rows of addresses.
    ///
    /// - Parameter view: The window's content.
    /// - Returns: The scroll view.
    private func rows(in view: NSView) throws -> NSScrollView {
        try XCTUnwrap(inputs(in: view).first?.view.enclosingScrollView)
    }

    // MARK: The sender

    /// A long sender is shortened; the label, the signed mark and the lock show in full.
    func testALongSenderLeavesRoomForTheMarks() async throws {
        let model: ComposeModel = try await makeModel(
            sender: "Alexandra Montgomery", email: "alexandra.montgomery@communications.department.example")
        let view: NSView = try await open(model)
        let sender: CGRect = try frame(of: "From", role: .button, in: view)
        let lock: CGRect = try frame(of: "Encrypt", in: view)
        XCTAssertEqual(sender.minX, 86, accuracy: 0.5, "after the padding, the label and the gap")
        // The signed mark is between them, 14 wide with 10 at both sides; the lock can be clicked 4 around it.
        XCTAssertEqual(lock.minX + 4, sender.maxX + 34, accuracy: 0.5)
        XCTAssertLessThanOrEqual(lock.maxX - 4, 620)
        XCTAssertLessThan(sender.height, 20, "one line")
        XCTAssertEqual(
            element("From", role: .button, in: view)?.spokenValue as? String,
            "Alexandra Montgomery <alexandra.montgomery@communications.department.example>")
    }

    /// A short sender is not shortened, and the marks come right after it.
    func testAShortSenderStaysWhole() async throws {
        let model: ComposeModel = try await makeModel(sender: "Bo Lind")
        let view: NSView = try await open(model)
        let sender: CGRect = try frame(of: "From", role: .button, in: view)
        let text: CGFloat = ("Bo Lind <me@example.test>" as NSString)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: Typography.size(13))]).width
        XCTAssertGreaterThan(sender.width, text + 40)
        XCTAssertLessThan(sender.width, text + 60)
        XCTAssertEqual(try frame(of: "Encrypt", in: view).minX + 4, sender.maxX + 34, accuracy: 0.5)
    }

    // MARK: The list of keys

    /// The list moves into the window when the lock is far to the right.
    func testTheListOfKeysStaysInTheWindow() async throws {
        OutgoingEncryptionSnapshotSample.showsKeys = true
        let model: ComposeModel = try await makeModel(
            sender: "Alexandra Montgomery", email: "alexandra@communications.example", to: Array(Self.ten.prefix(2)))
        let view: NSView = try await open(model)
        let card: CGRect = try frame(of: "Encrypted", in: view)
        XCTAssertEqual(card.maxX, 632, accuracy: 0.5)
        XCTAssertEqual(card.width, 352, accuracy: 0.5)
        XCTAssertGreaterThan(try frame(of: "Encrypt", in: view).maxX, 380, "the lock is far enough to the right for this test")
    }

    /// With ten people the list ends over the window's bottom edge, and its
    /// rows scroll to the last one.
    func testTheListOfKeysScrolls() async throws {
        OutgoingEncryptionSnapshotSample.showsKeys = true
        let view: NSView = try await open(try await makeModel(to: Self.ten))
        let lock: CGRect = try frame(of: "Encrypt", in: view)
        let card: CGRect = try frame(of: "Encrypted", in: view)
        XCTAssertEqual(card.minX, lock.minX + 4 - 12, accuracy: 0.5)
        XCTAssertEqual(card.maxY, 412, accuracy: 0.5)
        let scroll: NSScrollView = try XCTUnwrap(
            views(NSScrollView.self, in: view).first { card.insetBy(dx: -1, dy: -1).contains($0.shown) }?.view)
        let people: CGFloat = try XCTUnwrap(scroll.documentView).frame.height
        XCTAssertEqual(people, 460, accuracy: 1, "ten rows, 46 high")
        XCTAssertLessThan(scroll.contentView.bounds.height, 320)
    }

    // MARK: The recipients

    /// Ten recipients: the rows of addresses end where the subject begins,
    /// the text keeps a line, and the input can be seen.
    func testManyRecipientsCoverNothing() async throws {
        let model: ComposeModel = try await makeModel(to: Self.ten)
        model.reveal(.cc)
        model.reveal(.bcc)
        for address in Self.ten {
            model.typeAddress("\(address.replacingOccurrences(of: "bo", with: "ann")), ", in: .cc)
        }
        let view: NSView = try await openForMouse(model)
        // The From row ends 35 under the title bar.
        let top: CGFloat = 52 + 35
        let inputs: [(view: NSTextField, shown: CGRect)] = inputs(in: view)
        XCTAssertEqual(inputs.count, 4)
        let subject: CGRect = try XCTUnwrap(inputs.last).shown
        let chips: [CGRect] = views(RecipientMouseView.self, in: view).map(\.shown).filter { !$0.isEmpty }
        XCTAssertFalse(chips.isEmpty)
        for chip in chips {
            XCTAssertGreaterThanOrEqual(chip.minY, top)
            XCTAssertLessThanOrEqual(chip.maxY, subject.minY)
        }
        for field in AddressField.allCases {
            let row: CGRect = model.recipientZones.frame(of: .row(field)) ?? .null
            XCTAssertTrue(row.isNull || row.minY >= top && row.maxY <= subject.minY, "\(field): \(row)")
        }
        let text: CGRect = try XCTUnwrap(views(NSTextView.self, in: view).first { $0.view.isEditable && !$0.view.isFieldEditor })
            .shown
        XCTAssertGreaterThanOrEqual(text.height, 21)
        XCTAssertGreaterThan(text.minY, subject.maxY)
        XCTAssertLessThan(text.maxY, 370)

        let scroll: NSScrollView = try rows(in: view)
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.contentView.bounds.height + 50)
    }

    /// The line being typed in scrolls into view, whichever field it is in
    /// and as it wraps, and the user can scroll to the rest meanwhile.
    func testTheTypedLineIsInView() async throws {
        let model: ComposeModel = try await makeModel(to: Self.ten + Self.ten.map { "x" + $0 })
        model.reveal(.bcc)
        let view: NSView = try await open(model)
        let window: NSWindow = try XCTUnwrap(view.window)
        let scroll: NSScrollView = try rows(in: view)

        for (position, field) in [(1, AddressField.bcc), (0, .to)] {
            window.makeFirstResponder(inputs(in: view)[position].view)
            try await waitForLine(field, of: model, in: view, input: position)
            XCTAssertEqual(inputs(in: view)[position].shown.height, inputs(in: view)[position].view.frame.height, accuracy: 0.5, "\(field)")
        }

        // The first screen is the main display.
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else {
            throw XCTSkip("the display is off or asleep, and a scroll view does not scroll on it")
        }
        // The rows follow an event a little later, and on a busy Mac one can get lost.
        for _ in 0..<40 where scroll.contentView.bounds.minY > 0.5 {
            try scroll.scrollToTopAsUser()
            try await settle()
        }
        try await settle()
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 0.5, "it stays where the user scrolled")
        for address in Self.ten {
            model.typeAddress("y\(address), ", in: .to)
            try await waitForLine(.to, of: model, in: view, input: 0)
            let input: (view: NSTextField, shown: CGRect) = inputs(in: view)[0]
            XCTAssertEqual(input.shown.height, input.view.frame.height, accuracy: 0.5, address)
        }
    }

    /// In a window with room for everything nothing scrolls, and the rows
    /// are as high as their recipients.
    func testNothingScrollsWithRoom() async throws {
        let model: ComposeModel = try await makeModel(to: Self.ten)
        let view: NSView = try await open(model, size: CGSize(width: 760, height: 560))
        let scroll: NSScrollView = try rows(in: view)
        XCTAssertEqual(scroll.contentView.bounds.height, try XCTUnwrap(scroll.documentView).frame.height, accuracy: 0.5)
        XCTAssertEqual(scroll.contentView.bounds.width, 760, accuracy: 0.5)
    }

    /// A recipient dragged to the lower edge of the rows scrolls to Bcc and drops there.
    func testADragScrollsToTheRowBelow() async throws {
        let model: ComposeModel = try await makeModel(to: Self.ten + Self.ten.map { "x" + $0 })
        let view: NSView = try await openForMouse(model)
        let window: NSWindow = try XCTUnwrap(view.window)
        let chip: CGRect = try await restingChip(in: view)
        let count: Int = model.chips(in: .to).count

        /// Send a mouse event at a point from the top left.
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            window.sendEvent(
                try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: CGPoint(x: point.x, y: view.bounds.height - point.y), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        try send(.leftMouseDown, CGPoint(x: chip.midX, y: chip.midY))
        try send(.leftMouseDragged, CGPoint(x: chip.midX + 8, y: chip.midY))
        XCTAssertNotNil(model.recipientDrag)
        try await settle()
        let subject: CGRect = try XCTUnwrap(inputs(in: view).last).shown
        let edge: CGPoint = CGPoint(x: 300, y: subject.minY - 14)
        try send(.leftMouseDragged, edge)
        for _ in 0..<40 where model.recipientDrag?.target != .bcc {
            try await settle()
        }
        XCTAssertEqual(model.recipientDrag?.target, .bcc, "without moving the pointer")
        try send(.leftMouseDragged, CGPoint(x: 300, y: subject.midY))
        XCTAssertNil(model.recipientDrag?.target, "the subject is no place to drop")
        try send(.leftMouseUp, edge)
        XCTAssertEqual(model.chips(in: .to).count, count - 1)
        XCTAssertEqual(model.chips(in: .bcc).count, 1)
    }
}
