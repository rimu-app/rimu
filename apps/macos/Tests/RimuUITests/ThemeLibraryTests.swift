import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// Imported themes, name clashes, selection persistence, removal with undo,
/// the Mode × theme resolution, the Palette mapping and the web style prelude.
@MainActor
final class ThemeLibraryTests: XCTestCase {
    /// A fresh temporary folder for imported themes.
    private var folder: URL = URL(fileURLWithPath: "/")

    /// Make the folder.
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("themes-\(UUID().uuidString)")
    }

    /// Remove the folder and put the default theme back as the app-wide one.
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        ActiveTheme.shared.apply(BuiltInThemes.standard)
    }

    /// A theme file's bytes.
    ///
    /// - Parameters:
    ///   - name: The name.
    ///   - window: The light bg/window.
    /// - Returns: The file.
    private func file(_ name: String, window: String = "#FAF4ED") -> Data {
        Data(##"{"rimu_theme":1,"name":"\##(name)","light":{"bg/window":"\##(window)"},"dark":{}}"##.utf8)
    }

    /// Import selects the theme, copies the file byte for byte into the folder and clears the banner.
    func testImportSelectsAndCopies() throws {
        let library: ThemeLibrary = ThemeLibrary(folder: folder, store: MemoryPreferences())
        XCTAssertNil(library.importTheme(data: Data("{}".utf8), fileName: "bad.json"))
        XCTAssertEqual(library.importFailure?.banner.title, "Couldn't read bad.json")
        let bytes: Data = file("Rosé Pine")
        let theme: Theme? = library.importTheme(data: bytes, fileName: "rose-pine.json")
        XCTAssertEqual(theme?.name, "Rosé Pine")
        XCTAssertNil(library.importFailure)
        XCTAssertEqual(library.active.name, "Rosé Pine")
        XCTAssertEqual(library.themes.map(\.name), ["Mono", "Arctic", "Rimu", "Solarized", "Catppuccin", "Monokai", "Rosé Pine"])
        let stored: [URL] = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(try Data(contentsOf: stored[0]), bytes)
    }

    /// A failed import changes nothing but the banner, with the right detail.
    func testFailedImportShowsTheDetail() {
        let library: ThemeLibrary = ThemeLibrary(folder: folder, store: MemoryPreferences())
        library.importTheme(data: Data(##"{"rimu_theme":1,"name":"A"}"##.utf8), fileName: "a.json")
        XCTAssertEqual(library.importFailure?.banner.detail, "It is missing colours.")
        library.importTheme(data: Data("x".utf8), fileName: "b.json")
        XCTAssertEqual(library.importFailure?.banner.detail, "It isn't a Rimu theme file.")
        XCTAssertEqual(library.active.name, "Mono")
        XCTAssertEqual(library.themes.count, 6)
        library.clearImportFailure()
        XCTAssertNil(library.importFailure)
    }

    /// A name matching an imported theme replaces it in its place; a built-in name gets " 2".
    func testNameClashes() {
        let library: ThemeLibrary = ThemeLibrary(folder: folder, store: MemoryPreferences())
        library.importTheme(data: file("One", window: "#111111"), fileName: "1.json")
        library.importTheme(data: file("Two"), fileName: "2.json")
        library.importTheme(data: file("One", window: "#222222"), fileName: "1b.json")
        XCTAssertEqual(library.imported.map(\.name), ["One", "Two"])
        XCTAssertEqual(library.imported.first?.light[.bgWindow].hex, "#222222")
        XCTAssertEqual(library.active.name, "One")
        library.importTheme(data: file("Arctic"), fileName: "arctic.json")
        library.importTheme(data: file("monokai"), fileName: "m.json")
        XCTAssertEqual(library.imported.map(\.name), ["One", "Two", "Arctic 2", "monokai 2"])
        XCTAssertEqual(library.active.name, "monokai 2")
        XCTAssertEqual(library.themes.filter { $0.name == "Arctic" }.count, 1)
    }

    /// The selection and the imported themes survive a relaunch; a selection
    /// whose theme is gone falls back to the default.
    func testPersistenceAndFallback() throws {
        let store: MemoryPreferences = MemoryPreferences()
        let first: ThemeLibrary = ThemeLibrary(folder: folder, store: store)
        XCTAssertEqual(first.active.name, "Mono")
        first.importTheme(data: file("B"), fileName: "b.json")
        first.importTheme(data: file("A"), fileName: "a.json")
        first.select("Catppuccin")
        let second: ThemeLibrary = ThemeLibrary(folder: folder, store: store)
        XCTAssertEqual(second.active.name, "Catppuccin")
        XCTAssertEqual(second.imported.map(\.name), ["B", "A"], "import order, not name order")
        second.select("A")
        for url: URL in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: url)
        }
        let third: ThemeLibrary = ThemeLibrary(folder: folder, store: store)
        XCTAssertEqual(third.selectedName, "A")
        XCTAssertEqual(third.active.name, "Mono")
    }

    /// Mono is the default until a theme is chosen. The default is not stored,
    /// and a stored choice wins over it, Arctic's too.
    func testDefaultIsMonoUntilAThemeIsChosen() {
        let store: MemoryPreferences = MemoryPreferences()
        let fresh: ThemeLibrary = ThemeLibrary(folder: folder, store: store)
        XCTAssertEqual(BuiltInThemes.standard, BuiltInThemes.mono)
        XCTAssertEqual(fresh.active, BuiltInThemes.standard)
        XCTAssertNil(store.object(forKey: ThemeLibrary.selectionKey))
        fresh.select("Arctic")
        XCTAssertEqual(ThemeLibrary(folder: folder, store: store).active, BuiltInThemes.arctic)
    }

    /// Removing the selected theme switches to the default; restoring brings back the theme and the selection.
    func testRemoveAndRestore() throws {
        let library: ThemeLibrary = ThemeLibrary(folder: folder, store: MemoryPreferences())
        library.importTheme(data: file("One"), fileName: "1.json")
        library.importTheme(data: file("Two"), fileName: "2.json")
        XCTAssertNil(library.remove("Solarized"), "built-ins cannot be removed")
        XCTAssertNil(library.remove("Nope"))
        guard let removed = library.remove("Two") else { return XCTFail("not removed") }
        XCTAssertTrue(removed.wasSelected)
        XCTAssertEqual(library.active.name, "Mono")
        XCTAssertEqual(library.imported.map(\.name), ["One"])
        try library.restore(removed)
        XCTAssertEqual(library.imported.map(\.name), ["One", "Two"])
        XCTAssertEqual(library.active.name, "Two")
        library.select("Monokai")
        guard let other = library.remove("One") else { return XCTFail("not removed") }
        XCTAssertFalse(other.wasSelected)
        try library.restore(other)
        XCTAssertEqual(library.imported.map(\.name), ["One", "Two"], "back in its place")
        XCTAssertEqual(library.active.name, "Monokai")
    }

    /// Exporting writes a file that imports back to the same colours.
    func testExportImportsBackIdentically() throws {
        let library: ThemeLibrary = ThemeLibrary(folder: folder, store: MemoryPreferences())
        library.importTheme(data: file("Mine", window: "#ABCDEF"), fileName: "mine.json")
        let exported: Data = library.exportActive()
        XCTAssertEqual(library.exportFileName, "Mine.json")
        let back: Theme = try ThemeFile.parse(exported, origin: library.active.origin)
        XCTAssertEqual(back, library.active)
        library.select("Solarized")
        XCTAssertEqual(try ThemeFile.parse(library.exportActive(), origin: .builtIn), BuiltInThemes.solarized)
    }

    /// Mode × theme → the set and the forced appearance.
    func testModeAndThemeGiveTheSet() throws {
        let two: Theme = BuiltInThemes.monokai
        let darkOnly: Theme = try ThemeFile.parse(Data(##"{"rimu_theme":1,"name":"D","dark":{}}"##.utf8), origin: .builtIn)
        let lightOnly: Theme = try ThemeFile.parse(Data(##"{"rimu_theme":1,"name":"L","light":{}}"##.utf8), origin: .builtIn)
        for mode: AppearanceMode in AppearanceMode.allCases {
            for system: ReadingAppearance in ReadingAppearance.allCases {
                let expected: ReadingAppearance
                switch mode {
                case .system: expected = system
                case .light: expected = .light
                case .dark: expected = .dark
                }
                XCTAssertEqual(
                    ThemeResolution.activeSet(mode: mode, theme: two, systemAppearance: system), two.set(for: expected))
                XCTAssertEqual(
                    ThemeResolution.activeSet(mode: mode, theme: darkOnly, systemAppearance: system).scheme, .dark)
                XCTAssertEqual(
                    ThemeResolution.activeSet(mode: mode, theme: lightOnly, systemAppearance: system).scheme, .light)
                XCTAssertEqual(ThemeResolution.forcedAppearance(mode: mode, theme: darkOnly), .dark)
            }
            XCTAssertEqual(ThemeResolution.forcedAppearance(mode: mode, theme: two)?.appearanceName, mode.appearanceName)
        }
    }

    /// Every token is drawn by exactly one Palette colour.
    func testEveryTokenIsMappedOnce() {
        let tokens: [ThemeToken] = PaletteColor.allCases.map(\.token)
        XCTAssertEqual(tokens.count, ThemeToken.allCases.count)
        XCTAssertEqual(Set(tokens), Set(ThemeToken.allCases))
    }

    /// Palette colours resolve from the active theme, light and dark.
    func testPaletteFollowsTheActiveTheme() {
        ActiveTheme.shared.apply(BuiltInThemes.catppuccin)
        XCTAssertEqual(hex(Palette.textOnAccent, .darkAqua), "#1E1E2E")
        XCTAssertEqual(hex(Palette.textOnAccent, .aqua), "#FFFFFF")
        XCTAssertEqual(hex(Palette.window, .aqua), "#EFF1F5")
        XCTAssertEqual(hex(Palette.accountColor(at: 4), .darkAqua), "#A6E3A1")
        ActiveTheme.shared.apply(BuiltInThemes.arctic)
        XCTAssertEqual(hex(Palette.window, .aqua), "#F3F6F9")
        XCTAssertEqual(hex(Palette.window, .darkAqua), "#121922")
    }

    /// Applying a theme posts the change notification once (AppKit text recolours on it).
    func testApplyPostsANotification() {
        let posted: XCTestExpectation = expectation(forNotification: ActiveTheme.didChangeNotification, object: nil)
        ActiveTheme.shared.apply(BuiltInThemes.solarized)
        wait(for: [posted], timeout: 1)
    }

    /// The style prelude goes before the core's `</head>`, after its CSP; the
    /// paper card uses Arctic's light set.
    func testStylePrelude() {
        let document: String =
            "<!DOCTYPE html>\n<html>\n<head>\n<meta http-equiv=\"Content-Security-Policy\" content=\"x\">\n"
            + "<style id=\"rimu-base\">a{}</style>\n</head>\n<body>\n</head>\n</body>\n</html>\n"
        let style: String = ThemeStyle.style(for: BuiltInThemes.solarized, onPaper: false)
        XCTAssertTrue(style.contains("--rimu-text-primary:#073642;"))
        XCTAssertTrue(style.contains("@media (prefers-color-scheme:dark){:root{--rimu-text-primary:#e4ddca;"))
        let themed: String = ThemeStyle.inject(style, into: document)
        let csp: Range<String.Index>? = themed.range(of: "Content-Security-Policy")
        let prelude: Range<String.Index>? = themed.range(of: "rimu-theme")
        XCTAssertNotNil(csp)
        XCTAssertNotNil(prelude)
        if let csp, let prelude {
            XCTAssertLessThan(csp.lowerBound, prelude.lowerBound)
        }
        XCTAssertTrue(themed.contains("\(style)</head>\n<body>"))
        XCTAssertEqual(ThemeStyle.inject(style, into: "<p>no head</p>"), "<p>no head</p>")
        let paper: String = ThemeStyle.style(for: BuiltInThemes.monokai, onPaper: true)
        XCTAssertTrue(paper.contains("--rimu-bg-inset:#e4ebf1;"))
        XCTAssertFalse(paper.contains("#1c2631"), "the paper card never uses a dark set")
    }

    /// A colour's sRGB hex in an appearance.
    ///
    /// - Parameters:
    ///   - color: The colour.
    ///   - name: The appearance.
    /// - Returns: "#RRGGBB".
    private func hex(_ color: Color, _ name: NSAppearance.Name) -> String {
        var result: String = ""
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            let resolved: NSColor = NSColor(color).usingColorSpace(.sRGB) ?? .clear
            result = String(
                format: "#%02X%02X%02X", Int((resolved.redComponent * 255).rounded()),
                Int((resolved.greenComponent * 255).rounded()), Int((resolved.blueComponent * 255).rounded()))
        }
        return result
    }
}
