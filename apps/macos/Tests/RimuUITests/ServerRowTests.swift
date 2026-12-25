import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The server rows of the account form in a window: the fields grow with
/// their text, the security opens its menu, and leaving the address looks
/// it up. No network, no Keychain; the window is never ordered in.
@MainActor
final class ServerRowTests: XCTestCase {
    /// Close what a failed test may have left open.
    override func tearDown() async throws {
        TextMenuPanel.shared.close()
    }

    /// The form in a window.
    ///
    /// - Parameter address: The address typed before the form shows.
    /// - Returns: The fake core, the model and the window.
    private func makeForm(address: String) async -> (FakeMailService, OnboardingModel, NSWindow) {
        let service: FakeMailService = FakeMailService()
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { _, _, _ in }, keychain: { _, _ in nil })
        let model: OnboardingModel = OnboardingModel(service: service, secrets: secrets, opener: NoURLOpener())
        model.hostingDelay = .seconds(600)
        model.choose(.other)
        model.name = "Gleb"
        model.setEmail(address)
        await model.guessTask?.value
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 556), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AccountFormView(model: model))
        await settle(window)
        return (service, model, window)
    }

    /// Let SwiftUI update and lay out.
    ///
    /// - Parameter window: The window.
    private func settle(_ window: NSWindow) async {
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(20))
            window.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// Every view of a kind under a view.
    ///
    /// - Parameters:
    ///   - kind: The kind.
    ///   - view: The view.
    /// - Returns: The views, parents first.
    private func views<V: NSView>(_ kind: V.Type, in view: NSView?) -> [V] {
        guard let view else {
            return []
        }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
    }

    /// The field with a text.
    ///
    /// - Parameters:
    ///   - text: Its text.
    ///   - window: The window.
    /// - Returns: The field.
    private func field(_ text: String, in window: NSWindow) throws -> NSTextField {
        try XCTUnwrap(views(NSTextField.self, in: window.contentView).first { $0.stringValue == text })
    }

    /// Text typed at the end of the host widens the field, never scrolls it,
    /// and moves the port along.
    func testTheHostGrowsWithItsText() async throws {
        let (_, model, window) = await makeForm(address: "gleb@a.example")
        defer { window.close() }
        let host: NSTextField = try field("imap.a.example", in: window)
        let port: NSTextField = try field("993", in: window)
        let hostWidth: CGFloat = host.frame.width
        let portX: CGFloat = port.convert(port.bounds, to: nil).minX
        XCTAssertTrue(window.makeFirstResponder(host))
        let editor: NSTextView = try XCTUnwrap(host.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        let start: CGFloat? = (editor.superview as? NSClipView)?.bounds.minX
        for letter in ".WWWWmmmm" {
            editor.insertText(String(letter), replacementRange: editor.selectedRange())
            await settle(window)
            XCTAssertEqual((editor.superview as? NSClipView)?.bounds.minX, start, "the start stays in view after \(letter)")
        }
        XCTAssertEqual(model.imapHost, "imap.a.example.WWWWmmmm")
        XCTAssertTrue(model.serversEdited)
        XCTAssertGreaterThan(host.frame.width, hostWidth + 80)
        XCTAssertGreaterThan(port.convert(port.bounds, to: nil).minX, portX + 80)
    }

    /// A host longer than the row leaves the port and the security inside it.
    func testALongHostLeavesRoomForTheRest() async throws {
        let (_, model, window) = await makeForm(address: "gleb@a.example")
        defer { window.close() }
        model.imapHost = String(repeating: "long-name.", count: 12) + "example"
        model.chooseImapSecurity(.startTls)
        await settle(window)
        let anchor: MenuAnchorView = try XCTUnwrap(
            views(MenuAnchorView.self, in: window.contentView).first { $0.opener == ImapSecurityMenu.opener })
        let frame: CGRect = anchor.convert(anchor.bounds, to: nil)
        XCTAssertLessThanOrEqual(frame.maxX, 832 - 10 + 0.5)
        XCTAssertGreaterThan(frame.width, 72, "STARTTLS in full, and its arrow")
        XCTAssertGreaterThan(try field("143", in: window).frame.width, 20)
    }

    /// The menu hangs at the word; choosing STARTTLS changes the port shown.
    func testTheMenuChoosesTheSecurity() async throws {
        let (_, model, window) = await makeForm(address: "gleb@a.example")
        defer { window.close() }
        let anchor: MenuAnchorView = try XCTUnwrap(
            views(MenuAnchorView.self, in: window.contentView).first { $0.opener == ImapSecurityMenu.opener })
        ImapSecurityMenu.toggle(anchor: anchor, current: model.imapSecurity) { model.chooseImapSecurity($0) }
        let panel: TextMenuPanel = TextMenuPanel.shared
        XCTAssertEqual(panel.highlighted, "TLS")
        XCTAssertTrue(panel.handle(.down))
        XCTAssertTrue(panel.handle(.run))
        XCTAssertNil(panel.opener)
        XCTAssertEqual(model.imapSecurity, .startTls)
        await settle(window)
        XCTAssertNoThrow(try field("143", in: window))
    }

    /// Moving the cursor out of the address looks it up without the pause.
    func testLeavingTheAddressLooksItUp() async throws {
        let (service, model, window) = await makeForm(address: "gleb@a.example")
        defer { window.close() }
        let views: [NSTextField] = views(NSTextField.self, in: window.contentView)
        let address: NSTextField = try XCTUnwrap(views.first { $0.stringValue == "gleb@a.example" })
        XCTAssertTrue(window.makeFirstResponder(address))
        await settle(window)
        XCTAssertTrue(service.serverSearches.addresses.isEmpty)
        XCTAssertTrue(window.makeFirstResponder(try XCTUnwrap(views.first { $0 is NSSecureTextField })))
        await settle(window)
        await model.hostingTask?.value
        XCTAssertEqual(service.serverSearches.addresses, ["gleb@a.example"])
        XCTAssertFalse(model.isWaitingForServers)
    }
}
