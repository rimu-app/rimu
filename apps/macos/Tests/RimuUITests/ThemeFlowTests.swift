import AppKit
import XCTest

@testable import RimuUI

/// The Appearance pane's actions through the window model: selecting, the
/// open and save panels (faked), removal with the undo bar.
@MainActor
final class ThemeFlowTests: XCTestCase {
    /// Files written by a test.
    private var scratch: URL = URL(fileURLWithPath: "/")

    /// Make a scratch folder.
    override func setUp() async throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("theme-flow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    /// Remove it, put the default theme back and let the app follow the system again.
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: scratch)
        ActiveTheme.shared.apply(BuiltInThemes.standard)
        NSApp?.appearance = nil
    }

    /// Panels that answer with fixed locations.
    ///
    /// - Parameters:
    ///   - open: The open panel's answer.
    ///   - save: The save panel's answer.
    ///   - suggested: Receives the suggested file name.
    /// - Returns: The panels.
    private func panels(open: URL?, save: URL? = nil, suggested: ((String) -> Void)? = nil) -> ThemePanels {
        ThemePanels(chooseFile: { open }, chooseSaveLocation: { name in
            suggested?(name)
            return save
        })
    }

    /// A model with a themes folder in the scratch folder.
    ///
    /// - Returns: The model.
    private func makeModel() async -> AppModel {
        let rig: Rig = await Rig.make()
        return rig.model
    }

    /// Selecting a theme makes it the app-wide one.
    func testSelectAppliesAtOnce() async {
        let model: AppModel = await makeModel()
        model.selectTheme("Monokai")
        XCTAssertEqual(ActiveTheme.shared.theme.name, "Monokai")
        XCTAssertEqual(model.themes.active.name, "Monokai")
    }

    /// The open panel imports and selects; cancelling does nothing; a bad file shows the banner.
    func testImportThroughThePanel() async throws {
        let model: AppModel = await makeModel()
        let good: URL = scratch.appendingPathComponent("rose-pine.json")
        try Data(##"{"rimu_theme":1,"name":"Rosé Pine","light":{}}"##.utf8).write(to: good)
        let bad: URL = scratch.appendingPathComponent("broken.json")
        try Data("{".utf8).write(to: bad)
        await model.importThemeWithPanel(panels(open: nil))
        XCTAssertEqual(model.themes.themes.count, 6)
        await model.importThemeWithPanel(panels(open: bad))
        XCTAssertEqual(model.themes.importFailure?.banner.title, "Couldn't read broken.json")
        await model.importThemeWithPanel(panels(open: good))
        XCTAssertNil(model.themes.importFailure)
        XCTAssertEqual(ActiveTheme.shared.theme.name, "Rosé Pine")
    }

    /// The save panel gets "<name>.json" and the written file imports back identically.
    func testExportThroughThePanel() async throws {
        let model: AppModel = await makeModel()
        model.selectTheme("Catppuccin")
        let target: URL = scratch.appendingPathComponent("out.json")
        var suggested: String = ""
        let wrote: Bool = await model.exportThemeWithPanel(panels(open: nil, save: target, suggested: { suggested = $0 }))
        XCTAssertTrue(wrote)
        XCTAssertEqual(suggested, "Catppuccin.json")
        XCTAssertEqual(try ThemeFile.parse(Data(contentsOf: target), origin: .builtIn), BuiltInThemes.catppuccin)
        let cancelled: Bool = await model.exportThemeWithPanel(panels(open: nil, save: nil))
        XCTAssertFalse(cancelled)
    }

    /// Removing the selected theme switches to the default and offers "Removed <name>";
    /// Undo restores the theme and the selection.
    func testRemoveWithUndo() async throws {
        let model: AppModel = await makeModel()
        let file: URL = scratch.appendingPathComponent("night.json")
        try Data(##"{"rimu_theme":1,"name":"Night","dark":{}}"##.utf8).write(to: file)
        model.importTheme(from: file)
        XCTAssertEqual(ActiveTheme.shared.theme.name, "Night")
        model.removeTheme("Night")
        XCTAssertEqual(model.undo.offer?.label, "Removed Night")
        XCTAssertTrue(model.undo.offer.map(UndoToastStyle.showsInSettings) ?? false)
        XCTAssertEqual(ActiveTheme.shared.theme.name, "Mono")
        XCTAssertFalse(model.themes.themes.contains { $0.name == "Night" })
        await model.undoFromBar()
        XCTAssertEqual(model.themes.active.name, "Night")
        XCTAssertEqual(ActiveTheme.shared.theme.name, "Night")
    }
}
