import XCTest

@testable import RimuUI

/// The toggle's knob colour.
@MainActor
final class RimuToggleTests: XCTestCase {
    /// A switched-on knob is drawn with toggle/knob-on; a switched-off one is
    /// white (no palette colour).
    func testKnobUsesItsTokenOnlyWhenOn() {
        XCTAssertEqual(RimuToggle.knob(isOn: true), .toggleKnobOn)
        XCTAssertEqual(PaletteColor.toggleKnobOn.token, .toggleKnobOn)
        XCTAssertNil(RimuToggle.knob(isOn: false))
    }

    /// In every built-in theme the switched-on knob is white in the light set
    /// and the window background, so dark, in the dark set.
    func testKnobIsWhiteInLightAndDarkInDarkForEveryBuiltInTheme() {
        for theme: Theme in BuiltInThemes.all {
            XCTAssertEqual(theme.light[.toggleKnobOn].hex, "#FFFFFF", theme.name)
            XCTAssertEqual(theme.dark[.toggleKnobOn].hex, theme.dark[.bgWindow].hex, theme.name)
        }
    }
}
