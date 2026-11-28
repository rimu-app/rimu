import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// Key mapping, data directory resolution, list formatting and the undo model.
@MainActor
final class KeyboardAndSetupTests: XCTestCase {
    /// The Gmail keys map to commands; modified keys and other keys do not.
    func testKeyboardMap() {
        let expected: [(String, MailCommand)] = [
            ("j", .next), ("k", .previous), ("e", .archive), ("#", .trash), ("s", .toggleStar),
            ("U", .markUnread), ("I", .markRead), ("/", .focusSearch), ("\u{1B}", .clearSearch),
        ]
        for (characters, command) in expected {
            XCTAssertEqual(KeyboardMap.command(characters: characters, hasCommandLikeModifier: false), command)
        }
        XCTAssertNil(KeyboardMap.command(characters: "j", hasCommandLikeModifier: true))
        XCTAssertNil(KeyboardMap.command(characters: "u", hasCommandLikeModifier: false), "plain u is not Shift+U")
        XCTAssertNil(KeyboardMap.command(characters: "x", hasCommandLikeModifier: false))
    }

    /// Every command has a shortcut label and a defined mailbox requirement.
    func testEveryCommandIsDescribed() {
        for command in MailCommand.allCases {
            XCTAssertFalse(command.title.isEmpty)
            // Every command has a key except Add Account, which only has its menu item and palette entry.
            XCTAssertEqual(command.shortcutLabel.isEmpty, command == .addAccount, "\(command)")
            _ = AppModel.actsThroughMailbox(command)
        }
    }

    /// `SHIDE_DATA` overrides the default directory; models decide semantic search.
    func testDataDirectory() throws {
        let support: URL = URL(fileURLWithPath: "/tmp/support", isDirectory: true)
        XCTAssertEqual(DataDirectory.resolve(environment: [:], applicationSupport: support).url.path, "/tmp/support/Shide")
        XCTAssertEqual(
            DataDirectory.resolve(environment: ["SHIDE_DATA": "/tmp/other"], applicationSupport: support).url.path,
            "/tmp/other"
        )
        XCTAssertEqual(
            DataDirectory.resolve(environment: ["SHIDE_DATA": ""], applicationSupport: support).url.path,
            "/tmp/support/Shide"
        )

        let temp: URL = FileManager.default.temporaryDirectory.appendingPathComponent("shide-dd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        XCTAssertFalse(DataDirectory(url: temp).wantsSemanticSearch())
        try FileManager.default.createDirectory(at: temp.appendingPathComponent("models"), withIntermediateDirectories: true)
        XCTAssertTrue(DataDirectory(url: temp).wantsSemanticSearch())
    }

    /// Sender and subject placeholders and compact dates.
    func testFormatting() {
        var row: MessageRow = FakeMailService.row(id: 1, read: true)
        row.fromName = nil
        XCTAssertEqual(MessageFormatting.sender(of: row), "sender1@example.com")
        row.fromEmail = nil
        XCTAssertEqual(MessageFormatting.sender(of: row), "(no sender)")
        row.subject = ""
        XCTAssertEqual(MessageFormatting.subject(of: row), "(no subject)")

        let calendar: Calendar = Calendar(identifier: .gregorian)
        let now: Date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(MessageFormatting.listDate(nil, now: now, calendar: calendar), "")
        XCTAssertEqual(MessageFormatting.listDate(1_700_000_000 - 86_400, now: now, calendar: calendar), "Yesterday")
    }

    /// A newer offer replaces an older one; take() hands it over once.
    func testUndoModelReplacesAndTakes() {
        let undo: UndoModel = UndoModel(window: .seconds(60))
        undo.present(UndoOffer(kind: .move(.single(1), messageID: 1), label: "Archived"))
        undo.present(UndoOffer(kind: .flag(.single(2), messageID: 2), label: "Starred"))
        XCTAssertEqual(undo.offer?.kind, .flag(.single(2), messageID: 2))
        XCTAssertEqual(undo.take()?.messageID, 2)
        XCTAssertNil(undo.take())
    }
}

/// Clicks outside a text field end editing, so shortcuts work again.
final class FocusHandOffTests: XCTestCase {
    /// Only a click away from a field that is being edited ends editing.
    @MainActor
    func testClickElsewhereEndsEditing() {
        XCTAssertTrue(KeyCommandMonitor.shouldEndEditing(isEditing: true, clickedTextInput: false))
        XCTAssertFalse(KeyCommandMonitor.shouldEndEditing(isEditing: true, clickedTextInput: true))
        XCTAssertFalse(KeyCommandMonitor.shouldEndEditing(isEditing: false, clickedTextInput: false))
    }

    /// Text fields, editors and their subviews count as text inputs; other views do not.
    @MainActor
    func testTextInputsAreRecognisedThroughSubviews() {
        let field: NSTextField = NSTextField()
        let inner: NSView = NSView()
        field.addSubview(inner)
        XCTAssertTrue(KeyCommandMonitor.isTextInput(field))
        XCTAssertTrue(KeyCommandMonitor.isTextInput(inner))
        XCTAssertTrue(KeyCommandMonitor.isTextInput(NSTextView()))
        XCTAssertFalse(KeyCommandMonitor.isTextInput(NSView()))
        XCTAssertFalse(KeyCommandMonitor.isTextInput(nil))
    }
}
