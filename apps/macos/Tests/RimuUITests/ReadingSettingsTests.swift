import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Settings › Reading: the preferences, the font list, the two pop-up menus
/// and the pane's place in the sidebar.
@MainActor
final class ReadingSettingsTests: XCTestCase {
    /// Put the app-wide reading style back to the standard one.
    override func tearDown() async throws {
        await MainActor.run { ActiveReadingStyle.shared.apply(.standard) }
        try await super.tearDown()
    }

    /// A loaded model with one account and the given preferences.
    ///
    /// - Parameter preferences: Where the preferences live.
    /// - Returns: The model, loaded.
    private func makeApp(preferences: MemoryPreferences = MemoryPreferences()) async -> AppModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "one@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let environment: AppEnvironment = AppEnvironment(
            preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(),
            isAppActive: { false }, activateApp: {})
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(60),
            environment: environment
        )
        await model.loadInitialState()
        return model
    }

    /// Unset, the font is System, the size 15 and emails are not simplified.
    func testDefaults() {
        let reading: ReadingSettings = ReadingSettings(store: MemoryPreferences())
        XCTAssertNil(reading.fontFamily)
        XCTAssertEqual(reading.fontTitle, "System")
        XCTAssertEqual(reading.textSize, 15)
        XCTAssertFalse(reading.simplifiesEmails)
        XCTAssertEqual(ReadingSettings.textSizes, [13, 14, 15, 16, 17, 18, 20])
        XCTAssertEqual(ReadingSettings.serifFamily, "New York")
    }

    /// Every change is stored and read back by a new settings object; System
    /// removes the stored family.
    func testPersistenceRoundTrip() {
        let store: MemoryPreferences = MemoryPreferences()
        let reading: ReadingSettings = ReadingSettings(store: store)
        reading.fontFamily = "Georgia"
        reading.textSize = 18
        reading.simplifiesEmails = true
        XCTAssertEqual(store.object(forKey: "reading.fontFamily") as? String, "Georgia")
        XCTAssertEqual((store.object(forKey: "reading.textSize") as? NSNumber)?.intValue, 18)
        XCTAssertEqual(store.object(forKey: "reading.simplifyEmails") as? Bool, true)

        let again: ReadingSettings = ReadingSettings(store: store)
        XCTAssertEqual(again.fontFamily, "Georgia")
        XCTAssertEqual(again.fontTitle, "Georgia")
        XCTAssertEqual(again.textSize, 18)
        XCTAssertTrue(again.simplifiesEmails)

        again.fontFamily = nil
        XCTAssertNil(store.object(forKey: "reading.fontFamily"))
        XCTAssertNil(ReadingSettings(store: store).fontFamily)
    }

    /// A stored size that is not on offer, or not a number, reads as 15; an
    /// empty stored family reads as System.
    func testInvalidStoredValuesFallBack() {
        let store: MemoryPreferences = MemoryPreferences()
        store.set(19, forKey: "reading.textSize")
        store.set("", forKey: "reading.fontFamily")
        let reading: ReadingSettings = ReadingSettings(store: store)
        XCTAssertEqual(reading.textSize, 15)
        XCTAssertNil(reading.fontFamily)

        store.set("big", forKey: "reading.textSize")
        XCTAssertEqual(ReadingSettings(store: store).textSize, 15)
    }

    /// New York comes first, then the installed families A to Z ignoring
    /// case, without hidden "." families or a second New York.
    func testFontFamiliesOrderingAndFiltering() {
        let families: [String] = ReadingSettings.fontFamilies(
            installed: ["Times", ".SF NS", "avenir", "New York", "Georgia", "Avenir Next", ".Hidden"])
        XCTAssertEqual(families, ["New York", "avenir", "Avenir Next", "Georgia", "Times"])
        XCTAssertEqual(ReadingSettings.fontFamilies(installed: []), ["New York"])
    }

    /// The font menu lists System (checked by default), New York and the
    /// installed families; choosing a row sets the font, System clears it.
    func testFontMenuRows() async {
        let model: AppModel = await makeApp()
        model.reading.installedFamilySource = { ["Georgia", "Avenir"] }
        model.settings.select(.reading)
        model.toggleGeneralMenu(.emailFont)
        let rows: [GeneralMenuRow] = model.generalMenuRows(.emailFont)
        XCTAssertEqual(rows.map(\.title), ["System", "New York", "Avenir", "Georgia"])
        XCTAssertEqual(rows.map(\.isCurrent), [true, false, false, false])
        XCTAssertTrue(rows.allSatisfy { $0.dotIndex == nil && $0.icon == nil })
        XCTAssertEqual(model.settings.generalMenu?.highlighted, 0)

        model.chooseGeneralMenuRow(3)
        XCTAssertEqual(model.reading.fontFamily, "Georgia")
        XCTAssertNil(model.settings.generalMenu)

        model.toggleGeneralMenu(.emailFont)
        XCTAssertEqual(model.settings.generalMenu?.highlighted, 3)
        XCTAssertEqual(model.generalMenuRows(.emailFont).map(\.isCurrent), [false, false, false, true])
        model.chooseGeneralMenuRow(0)
        XCTAssertNil(model.reading.fontFamily)
    }

    /// The font list is read when the menu opens, not on every redraw.
    func testFontListReadOncePerOpening() async {
        let model: AppModel = await makeApp()
        var reads: Int = 0
        model.reading.installedFamilySource = {
            reads += 1
            return ["Georgia"]
        }
        model.toggleGeneralMenu(.emailFont)
        let afterOpening: Int = reads
        _ = model.generalMenuRows(.emailFont)
        _ = model.generalMenuRows(.emailFont)
        model.moveGeneralMenuHighlight(by: 1)
        XCTAssertEqual(reads, afterOpening)
        model.settings.closeGeneralMenu()
        model.toggleGeneralMenu(.emailFont)
        XCTAssertEqual(reads, afterOpening + 1)
    }

    /// The size menu lists the sizes with a check on 15; choosing one sets it.
    func testTextSizeMenuRows() async {
        let model: AppModel = await makeApp()
        model.toggleGeneralMenu(.textSize)
        let rows: [GeneralMenuRow] = model.generalMenuRows(.textSize)
        XCTAssertEqual(rows.map(\.title), ["13", "14", "15", "16", "17", "18", "20"])
        XCTAssertEqual(rows.firstIndex(where: \.isCurrent), 2)
        XCTAssertEqual(model.settings.generalMenu?.highlighted, 2)
        model.chooseGeneralMenuRow(6)
        XCTAssertEqual(model.reading.textSize, 20)
        XCTAssertNil(model.settings.generalMenu)
    }

    /// The model's reading preferences come from the environment's store.
    func testAppModelReadsStoredPreferences() async {
        let preferences: MemoryPreferences = MemoryPreferences()
        preferences.set("Georgia", forKey: "reading.fontFamily")
        preferences.set(17, forKey: "reading.textSize")
        preferences.set(true, forKey: "reading.simplifyEmails")
        let model: AppModel = await makeApp(preferences: preferences)
        XCTAssertEqual(model.reading.fontFamily, "Georgia")
        XCTAssertEqual(model.reading.textSize, 17)
        XCTAssertTrue(model.reading.simplifiesEmails)
    }

    /// Reading sits right after Appearance, titled "Reading" with the book icon.
    func testPaneOrderTitleAndIcon() throws {
        let panes: [SettingsPane] = SettingsPane.allCases
        let appearance: Int = try XCTUnwrap(panes.firstIndex(of: .appearance))
        XCTAssertEqual(panes[appearance + 1], .reading)
        XCTAssertEqual(SettingsPane.reading.title, "Reading")
        XCTAssertEqual(SettingsPane.reading.icon, .reader)
        XCTAssertEqual(SettingsPane(snapshotName: "reading"), .reading)
        XCTAssertEqual(SettingsPane(snapshotName: "Reading"), .reading)
    }

    /// The font menu hangs 8 under its pop-up button, left edges aligned,
    /// and shows 8 rows (234 high) before it scrolls; the size menu hangs 3
    /// under its button like "Undo send" and shows every row.
    func testMenuPlacement() {
        let font: PopUpMenuPlacement = PopUpMenuPlacement(menu: .emailFont)
        XCTAssertEqual(font.leadingInset, 0)
        XCTAssertEqual(font.overlap, -8)
        XCTAssertEqual(font.maxVisibleRows, 8)
        XCTAssertEqual(font.peek, 0)
        XCTAssertEqual(PopUpMenu.height(rowCount: 40, maxVisibleRows: font.maxVisibleRows, peek: font.peek), 234)
        let button: CGRect = CGRect(x: 198, y: 74, width: 84, height: 30)
        XCTAssertEqual(font.origin(row: button, rowCount: 40, paneHeight: 620), CGPoint(x: 198, y: 112))

        let size: PopUpMenuPlacement = PopUpMenuPlacement(menu: .textSize)
        XCTAssertEqual(size, PopUpMenuPlacement(menu: .undoSend))
        let sizeButton: CGRect = CGRect(x: 198, y: 138, width: 53, height: 30)
        XCTAssertEqual(size.origin(row: sizeButton, rowCount: 7, paneHeight: 620), CGPoint(x: 198, y: 171))
    }
}
