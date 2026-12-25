import XCTest

@testable import RimuUI

/// The theme file format: every rule of the spec, the failure details and the round trip.
final class ThemeFileTests: XCTestCase {
    /// Parse a JSON text as a theme file.
    ///
    /// - Parameter json: The file's text.
    /// - Returns: The theme.
    /// - Throws: `ThemeFileError`.
    private func parse(_ json: String) throws -> Theme {
        try ThemeFile.parse(Data(json.utf8), origin: .builtIn)
    }

    /// Assert that a file is refused with an error.
    ///
    /// - Parameters:
    ///   - json: The file's text.
    ///   - expected: The error.
    ///   - line: The caller's line.
    private func assertRefused(_ json: String, _ expected: ThemeFileError, line: UInt = #line) {
        XCTAssertThrowsError(try parse(json), line: line) { error in
            XCTAssertEqual(error as? ThemeFileError, expected, line: line)
        }
    }

    /// Colours read and write as #RRGGBB or #RRGGBBAA.
    func testColourText() {
        XCTAssertEqual(ThemeColor(hex: "#F3F6F9")?.rgba, 0xF3F6_F9FF)
        XCTAssertEqual(ThemeColor(hex: "#0f1b2647")?.rgba, 0x0F1B_2647)
        XCTAssertEqual(ThemeColor(rgba: 0x0F1B_2647).hex, "#0F1B2647")
        XCTAssertEqual(ThemeColor(rgba: 0xF3F6_F9FF).hex, "#F3F6F9")
        XCTAssertEqual(ThemeColor(rgba: 0xF3F6_F9FF).css, "#f3f6f9")
        for bad: String in ["F3F6F9", "#FFF", "#F3F6F9F", "#GGGGGG", "#F3F6F9FF00", "red", "", "#", "#+3F6F9"] {
            XCTAssertNil(ThemeColor(hex: bad), bad)
        }
    }

    /// The generated built-ins match the Figma sanity values and have every token but traffic/*.
    func testBuiltInsFromFigma() {
        XCTAssertEqual(BuiltInThemes.all.map(\.name), ["Arctic", "Rimu", "Solarized", "Catppuccin", "Monokai", "Mono"])
        XCTAssertEqual(BuiltInThemes.arctic.light[.bgWindow].hex, "#F3F6F9")
        XCTAssertEqual(BuiltInThemes.arctic.light[.accentDefault].hex, "#1F7AA3")
        XCTAssertEqual(BuiltInThemes.catppuccin.dark[.textOnAccent].hex, "#1E1E2E")
        XCTAssertEqual(BuiltInThemes.arctic.light[.bgOverlay].hex, "#0F1B2647")
        XCTAssertFalse(ThemeToken.allCases.contains { $0.rawValue.hasPrefix("traffic/") })
        XCTAssertEqual(ThemeToken.allCases.count, 56)
        for theme: Theme in BuiltInThemes.all {
            XCTAssertEqual(theme.light.colors.count, ThemeToken.allCases.count, theme.name)
            XCTAssertEqual(theme.dark.colors.count, ThemeToken.allCases.count, theme.name)
            XCTAssertEqual(theme.light.scheme, .light)
            XCTAssertEqual(theme.dark.scheme, .dark)
        }
    }

    /// A full file with both sets reads every colour.
    func testBothSets() throws {
        let theme: Theme = try parse(
            ##"{"rimu_theme":1,"name":"  Rosé Pine  ","author":"Someone","light":{"bg/window":"#FAF4ED"},"dark":{"bg/window":"#191724"}}"##)
        XCTAssertEqual(theme.name, "Rosé Pine")
        XCTAssertEqual(theme.author, "Someone")
        XCTAssertEqual(theme.light[.bgWindow].hex, "#FAF4ED")
        XCTAssertEqual(theme.dark[.bgWindow].hex, "#191724")
        XCTAssertFalse(theme.hasSingleSet)
    }

    /// A missing token takes Arctic's value for the same mode.
    func testMissingTokensTakeArcticForTheSameMode() throws {
        let theme: Theme = try parse(##"{"rimu_theme":1,"name":"A","light":{},"dark":{"text/primary":"#010203"}}"##)
        for token: ThemeToken in ThemeToken.allCases {
            XCTAssertEqual(theme.light[token], BuiltInThemes.arctic.light[token], token.rawValue)
        }
        XCTAssertEqual(theme.dark[.textPrimary].hex, "#010203")
        XCTAssertEqual(theme.dark[.bgWindow], BuiltInThemes.arctic.dark[.bgWindow])
    }

    /// One set alone is used for both modes, completed from Arctic's set of its own mode.
    func testOneSetIsUsedForBothModes() throws {
        let light: Theme = try parse(##"{"rimu_theme":1,"name":"L","light":{"bg/window":"#FFFFFF"}}"##)
        XCTAssertEqual(light.light, light.dark)
        XCTAssertEqual(light.dark.scheme, .light)
        XCTAssertEqual(light.dark[.textPrimary], BuiltInThemes.arctic.light[.textPrimary])
        let dark: Theme = try parse(##"{"rimu_theme":1,"name":"D","dark":{"bg/window":"#000000"},"light":null}"##)
        XCTAssertEqual(dark.light, dark.dark)
        XCTAssertEqual(dark.light.scheme, .dark)
        XCTAssertEqual(dark.light[.textPrimary], BuiltInThemes.arctic.dark[.textPrimary])
        XCTAssertTrue(dark.hasSingleSet)
    }

    /// A file made before border/control and accent/button existed takes them
    /// from its own border/strong and accent/default, per section.
    func testNewTokensFallBackToTheFilesOwnTokens() throws {
        let theme: Theme = try parse(
            ##"{"rimu_theme":1,"name":"Old","light":{"border/strong":"#112233","accent/default":"#445566"},"##
                + ##""dark":{"border/strong":"#778899"}}"##)
        XCTAssertEqual(theme.light[.borderControl].hex, "#112233")
        XCTAssertEqual(theme.light[.accentButton].hex, "#445566")
        XCTAssertEqual(theme.dark[.borderControl].hex, "#778899")
        // No accent/default in the dark section: Arctic's accent/button for that mode.
        XCTAssertEqual(theme.dark[.accentButton], BuiltInThemes.arctic.dark[.accentButton])
    }

    /// A file made before marker/* existed takes each from its own initials
    /// colour of the same name; one it gives is kept.
    func testMarkerTokensFallBackToTheFilesInitialsColours() throws {
        let theme: Theme = try parse(
            ##"{"rimu_theme":1,"name":"Old","light":{"avatar/blue-fg":"#112233","avatar/pink-fg":"#445566","marker/pink":"#778899"}}"##)
        XCTAssertEqual(theme.light[.markerBlue].hex, "#112233")
        XCTAssertEqual(theme.light[.markerPink].hex, "#778899")
        XCTAssertEqual(theme.light[.markerGreen], BuiltInThemes.arctic.light[.markerGreen])
    }

    /// A file that gives border/control and accent/button keeps them.
    func testNewTokensGivenAreKept() throws {
        let theme: Theme = try parse(
            ##"{"rimu_theme":1,"name":"New","light":{"border/strong":"#112233","border/control":"#010101","##
                + ##""accent/default":"#445566","accent/button":"#020202"}}"##)
        XCTAssertEqual(theme.light[.borderControl].hex, "#010101")
        XCTAssertEqual(theme.light[.accentButton].hex, "#020202")
    }

    /// A file with neither the new tokens nor their sources takes Arctic's values.
    func testNewTokensWithoutSourcesTakeArctic() throws {
        let theme: Theme = try parse(##"{"rimu_theme":1,"name":"Bare","light":{}}"##)
        XCTAssertEqual(theme.light[.borderControl], BuiltInThemes.arctic.light[.borderControl])
        XCTAssertEqual(theme.light[.accentButton], BuiltInThemes.arctic.light[.accentButton])
    }

    /// Unknown keys are ignored, traffic/* included, whatever their values.
    func testUnknownKeysAreIgnored() throws {
        let theme: Theme = try parse(
            ##"{"rimu_theme":1,"name":"U","extra":[1,2],"light":{"traffic/close":"nope","bg/nothing":5,"bg/window":"#123456"}}"##)
        XCTAssertEqual(theme.light[.bgWindow].hex, "#123456")
    }

    /// Lower-case hex and #RRGGBBAA are accepted.
    func testAlphaAndLowerCase() throws {
        let theme: Theme = try parse(##"{"rimu_theme":1,"name":"A","dark":{"bg/overlay":"#0000008c","bg/window":"#abcdef"}}"##)
        XCTAssertEqual(theme.dark[.bgOverlay].alpha, 0x8C)
        XCTAssertEqual(theme.dark[.bgWindow].hex, "#ABCDEF")
    }

    /// The version must be the number 1.
    func testVersion() {
        assertRefused(##"{"name":"A","light":{}}"##, .unsupportedVersion)
        assertRefused(##"{"rimu_theme":2,"name":"A","light":{}}"##, .unsupportedVersion)
        assertRefused(##"{"rimu_theme":"1","name":"A","light":{}}"##, .unsupportedVersion)
        assertRefused(##"{"rimu_theme":true,"name":"A","light":{}}"##, .unsupportedVersion)
        assertRefused(##"{"rimu_theme":1.5,"name":"A","light":{}}"##, .unsupportedVersion)
        XCTAssertNoThrow(try parse(##"{"rimu_theme":1.0,"name":"A","light":{}}"##))
    }

    /// The name is required and 1 to 40 characters after trimming.
    func testName() throws {
        assertRefused(##"{"rimu_theme":1,"light":{}}"##, .badName)
        assertRefused(##"{"rimu_theme":1,"name":"","light":{}}"##, .badName)
        assertRefused(##"{"rimu_theme":1,"name":"   ","light":{}}"##, .badName)
        assertRefused(##"{"rimu_theme":1,"name":7,"light":{}}"##, .badName)
        assertRefused(##"{"rimu_theme":1,"name":"\##(String(repeating: "a", count: 41))","light":{}}"##, .badName)
        XCTAssertEqual(
            try parse(##"{"rimu_theme":1,"name":"\##(String(repeating: "é", count: 40))","light":{}}"##).name.count, 40)
        XCTAssertEqual(try parse(##"{"rimu_theme":1,"name":"x","light":{}}"##).name, "x")
    }

    /// At least one of light and dark; each must be an object.
    func testSections() {
        assertRefused(##"{"rimu_theme":1,"name":"A"}"##, .noColours)
        assertRefused(##"{"rimu_theme":1,"name":"A","light":null,"dark":null}"##, .noColours)
        assertRefused(##"{"rimu_theme":1,"name":"A","light":"#FFFFFF"}"##, .sectionNotAnObject("light"))
        assertRefused(##"{"rimu_theme":1,"name":"A","light":{},"dark":[]}"##, .sectionNotAnObject("dark"))
    }

    /// One invalid colour of a known token fails the whole file.
    func testInvalidColourFailsTheFile() {
        assertRefused(##"{"rimu_theme":1,"name":"A","light":{"bg/window":"#FFF"}}"##, .invalidColour(token: "bg/window"))
        assertRefused(
            ##"{"rimu_theme":1,"name":"A","light":{"bg/window":"#FFFFFF"},"dark":{"text/primary":12}}"##,
            .invalidColour(token: "text/primary"))
        assertRefused(##"{"rimu_theme":1,"name":"A","dark":{"accent/default":"blue"}}"##, .invalidColour(token: "accent/default"))
    }

    /// Not JSON, not UTF-8, not an object.
    func testNotJSON() {
        assertRefused("not json", .notJSON)
        assertRefused("", .notJSON)
        assertRefused(##"[{"rimu_theme":1}]"##, .notAnObject)
        let utf16: Data = ##"{"rimu_theme":1,"name":"A","light":{}}"##.data(using: .utf16) ?? Data()
        XCTAssertThrowsError(try ThemeFile.parse(utf16, origin: .builtIn)) { error in
            XCTAssertEqual(error as? ThemeFileError, .notJSON)
        }
    }

    /// At most 64 KB: exactly 64 KB reads, one byte more is refused.
    func testSizeCap() throws {
        let base: String = ##"{"rimu_theme":1,"name":"Big","light":{}}"##
        let padded: String = String(base.dropLast()) + String(repeating: " ", count: ThemeFile.maxBytes - base.utf8.count) + "}"
        XCTAssertEqual(padded.utf8.count, ThemeFile.maxBytes)
        XCTAssertEqual(try parse(padded).name, "Big")
        XCTAssertThrowsError(try parse(padded + " ")) { error in
            XCTAssertEqual(error as? ThemeFileError, .tooLarge)
        }
    }

    /// Which errors say "isn't a Rimu theme file" and which "missing colours".
    func testFailureDetails() {
        let notATheme: [ThemeFileError] = [
            .tooLarge, .notJSON, .notAnObject, .unsupportedVersion, .badName, .sectionNotAnObject("light"),
        ]
        for error: ThemeFileError in notATheme {
            XCTAssertEqual(error.failure, .notAThemeFile, "\(error)")
        }
        XCTAssertEqual(ThemeFileError.noColours.failure, .missingColours)
        XCTAssertEqual(ThemeFileError.invalidColour(token: "bg/window").failure, .missingColours)
        XCTAssertEqual(ThemeFileFailure.notAThemeFile.detail, "It isn't a Rimu theme file.")
        XCTAssertEqual(ThemeFileFailure.missingColours.detail, "It is missing colours.")
        let banner: BannerContent = ThemeImportFailure(fileName: "rose-pine.json", failure: .notAThemeFile).banner
        XCTAssertEqual(banner, BannerContent(kind: .danger, title: "Couldn't read rose-pine.json", detail: "It isn't a Rimu theme file.", action: ""))
    }

    /// Writing a theme and reading it back gives the same theme: built-ins,
    /// single-set themes, alpha and author.
    func testRoundTrip() throws {
        let single: Theme = try parse(##"{"rimu_theme":1,"name":"Night","author":"Me","dark":{"bg/overlay":"#01020304"}}"##)
        for theme: Theme in BuiltInThemes.all + [single] {
            let back: Theme = try ThemeFile.parse(ThemeFile.serialize(theme), origin: .builtIn)
            XCTAssertEqual(back, theme, theme.name)
        }
        let text: String = String(decoding: ThemeFile.serialize(single), as: UTF8.self)
        XCTAssertFalse(text.contains("\"light\""), "a single-set theme writes only its own section")
        XCTAssertFalse(text.contains("traffic/"))
    }
}
