import RimuCore
import XCTest

@testable import RimuUI

/// The main window's columns are as the user left them at the next launch.
@MainActor
final class MainColumnsTests: XCTestCase {
    /// The design's columns until something is changed.
    func testDefaults() {
        let columns: MainColumns = MainColumns(store: MemoryPreferences())
        XCTAssertTrue(columns.showsSidebar)
        XCTAssertEqual(columns.sidebarWidth, 232)
        XCTAssertEqual(columns.listWidth, 380)
    }

    /// Hiding the sidebar is kept at once, widths when a drag ends.
    func testTheyAreRemembered() {
        let store: MemoryPreferences = MemoryPreferences()
        let columns: MainColumns = MainColumns(store: store)
        columns.showsSidebar = false
        columns.sidebarWidth = 260
        columns.listWidth = 444.5
        XCTAssertEqual(MainColumns(store: store).sidebarWidth, 232, "still being dragged")
        columns.saveWidths()

        let next: MainColumns = MainColumns(store: store)
        XCTAssertFalse(next.showsSidebar)
        XCTAssertEqual(next.sidebarWidth, 260)
        XCTAssertEqual(next.listWidth, 444.5)
        next.showsSidebar = true
        XCTAssertTrue(MainColumns(store: store).showsSidebar)
    }

    /// Stored widths are kept within the limits; what is no width counts as unset.
    func testStoredWidthsAreClamped() {
        let store: MemoryPreferences = MemoryPreferences()
        store.set(5000.0, forKey: MainColumns.Keys.sidebarWidth)
        store.set(-3.0, forKey: MainColumns.Keys.listWidth)
        XCTAssertEqual(MainColumns(store: store).sidebarWidth, MainColumns.sidebarWidths.upperBound)
        XCTAssertEqual(MainColumns(store: store).listWidth, MainColumns.listWidths.lowerBound)
        store.set(Double.nan, forKey: MainColumns.Keys.sidebarWidth)
        store.set("wide", forKey: MainColumns.Keys.listWidth)
        XCTAssertEqual(MainColumns(store: store).sidebarWidth, 232)
        XCTAssertEqual(MainColumns(store: store).listWidth, 380)
    }

    /// The window model keeps them in the app's preferences.
    func testTheModelUsesThePreferences() {
        let store: MemoryPreferences = MemoryPreferences()
        MainColumns(store: store).showsSidebar = false
        let model: AppModel = AppModel(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            environment: AppEnvironment(
                preferences: store, dock: NoDockBadge(), notifications: NoNotifications(), isAppActive: { false }, activateApp: {}))
        XCTAssertFalse(model.columns.showsSidebar)
    }

    /// A small window has no sidebar column; its button opens the sidebar
    /// over the list, and the choice for a wider window stays.
    func testASmallWindowOpensTheSidebarOverTheList() {
        let store: MemoryPreferences = MemoryPreferences()
        let columns: MainColumns = MainColumns(store: store)
        columns.windowResized(to: 1100)
        XCTAssertTrue(columns.showsSidebarColumn)
        columns.windowResized(to: 1099)
        XCTAssertFalse(columns.showsSidebarColumn)
        XCTAssertFalse(columns.showsSidebarOverList)

        columns.toggleSidebar()
        XCTAssertTrue(columns.showsSidebarOverList)
        XCTAssertFalse(columns.showsSidebarColumn)
        columns.windowResized(to: 950)
        XCTAssertTrue(columns.showsSidebarOverList, "still small")
        columns.toggleSidebar()
        XCTAssertFalse(columns.showsSidebarOverList)
        columns.revealSidebar()
        XCTAssertTrue(columns.showsSidebarOverList)

        columns.windowResized(to: 1400)
        XCTAssertFalse(columns.showsSidebarOverList)
        XCTAssertTrue(columns.showsSidebarColumn)
        XCTAssertTrue(MainColumns(store: store).showsSidebar)
    }

    /// A sidebar hidden in a wide window stays hidden after a small one.
    func testAHiddenSidebarStaysHidden() {
        let columns: MainColumns = MainColumns(store: MemoryPreferences())
        columns.toggleSidebar()
        columns.windowResized(to: 900)
        columns.toggleSidebar()
        columns.windowResized(to: 1400)
        XCTAssertFalse(columns.showsSidebarColumn)
        columns.revealSidebar()
        XCTAssertTrue(columns.showsSidebarColumn)
    }

    /// Choosing a mailbox closes the sidebar over the list, and Esc does
    /// before it clears a search.
    func testChoosingAMailboxAndEscCloseTheSidebar() async {
        let model: AppModel = AppModel(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}))
        model.columns.windowResized(to: 900)
        model.columns.toggleSidebar()
        await model.select(.smart(.starred))
        XCTAssertFalse(model.columns.showsSidebarOverList)

        XCTAssertFalse(model.canPerform(.clearSearch))
        model.columns.toggleSidebar()
        XCTAssertTrue(model.canPerform(.clearSearch))
        await model.perform(.clearSearch)
        XCTAssertFalse(model.columns.showsSidebarOverList)
    }

    /// A snapshot run neither reads nor writes the user's columns.
    func testASnapshotRunHasItsOwn() {
        let store: MemoryPreferences = MemoryPreferences()
        MainColumns(store: store).showsSidebar = false
        let snapshot: PreferenceStore = MainColumns.preferences(store, environment: ["RIMU_SNAPSHOT_DIR": "/tmp/shots"])
        let columns: MainColumns = MainColumns(store: snapshot)
        XCTAssertTrue(columns.showsSidebar)
        columns.listWidth = 500
        columns.saveWidths()
        XCTAssertEqual(MainColumns(store: store).listWidth, 380)
        XCTAssertTrue(MainColumns.preferences(store, environment: [:]) === store)
        XCTAssertTrue(MainColumns.preferences(store, environment: ["RIMU_SNAPSHOT_DIR": ""]) === store)
    }
}
