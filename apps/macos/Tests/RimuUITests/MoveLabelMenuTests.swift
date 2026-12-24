import RimuCore
import XCTest

@testable import RimuUI

/// Move and Label in the menus and the palette: they open the pickers `v` and `l` open.
@MainActor
final class MoveLabelMenuTests: XCTestCase {
    /// A Gmail account (inbox 10 with conversations 1 and 2, label 12) and an
    /// IMAP account (inbox 20 with conversation 6, folder 21).
    ///
    /// - Returns: The model, showing all inboxes.
    private func makeModel() async -> AppModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@gmail.com", displayName: "Work", usesLabels: true)
        service.addAccount(id: 2, email: "p@home.example", displayName: "Personal")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 12, accountID: 1, name: "Clients", kind: .folder)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 21, accountID: 2, name: "Projects", kind: .folder)
        service.addMessages([1, 2], to: 10)
        service.addMessages([6], to: 20)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        return model
    }

    /// In the Message menu after Snooze, as in the right-click menu, with their keys in the title.
    func testPlaceInTheMessageMenu() {
        let message: [MailCommand] = MailCommand.allCases.filter { $0.group == .message }
        XCTAssertEqual(Array(message.prefix(6)), [.archive, .trash, .spam, .snooze, .move, .label])
        XCTAssertEqual(MailCommand.move.menuTitle(in: .gmail), "Move  (V)")
        XCTAssertEqual(MailCommand.label.menuTitle(in: .gmail), "Label  (L)")
        XCTAssertEqual(MailCommand.move.menuTitle(in: .outlook), "Move")
        XCTAssertNotNil(MailCommand.move.menuShortcut(in: .outlook))
    }

    /// The menu items open the pickers; without a conversation they are off, and Label is for Gmail only.
    func testTheMenuOpensThePickers() async throws {
        let model: AppModel = await makeModel()
        XCTAssertFalse(model.menuEnables(.move))
        XCTAssertFalse(model.menuEnables(.label))
        await model.open(1)
        XCTAssertTrue(model.menuEnables(.move))
        XCTAssertTrue(model.menuEnables(.label))

        await model.startFromMenu(.move)?.value
        XCTAssertEqual(try XCTUnwrap(model.movePicker).purpose, .move)
        model.closeMovePicker()
        await model.startFromMenu(.label)?.value
        XCTAssertEqual(try XCTUnwrap(model.movePicker).purpose, .label)
        model.closeMovePicker()

        await model.open(6)
        XCTAssertTrue(model.menuEnables(.move))
        XCTAssertFalse(model.menuEnables(.label))
    }

    /// Conversations of two accounts cannot be moved or labelled together.
    func testASelectionAcrossAccounts() async {
        let model: AppModel = await makeModel()
        await model.open(1)
        await model.perform(.selectAll)
        XCTAssertFalse(model.menuEnables(.move))
        XCTAssertFalse(model.menuEnables(.label))
        XCTAssertTrue(model.menuEnables(.archive))
    }

    /// The palette lists both among the actions, with their keys, and opens the pickers.
    func testThePaletteOpensThePickers() async throws {
        let model: AppModel = await makeModel()
        await model.open(6)
        let label: PaletteEntry = try XCTUnwrap(model.paletteEntries().first { $0.action == .command(.label) })
        XCTAssertEqual(label.title, "Label")
        XCTAssertEqual(label.section, .actions)
        XCTAssertEqual(label.disabledReason, "Gmail only")

        await model.open(1)
        for (command, title, key, purpose) in [
            (MailCommand.move, "Move", "V", MovePickerModel.Purpose.move), (.label, "Label", "L", .label),
        ] {
            model.openPalette()
            let entry: PaletteEntry = try XCTUnwrap(model.paletteEntries().first { $0.action == .command(command) })
            XCTAssertEqual(entry.title, title)
            XCTAssertEqual(entry.shortcut, key)
            XCTAssertNil(entry.disabledReason)
            await model.startPaletteEntry(entry).value
            XCTAssertFalse(model.palette.isOpen)
            XCTAssertEqual(try XCTUnwrap(model.movePicker).purpose, purpose)
            model.closeMovePicker()
        }
    }
}
