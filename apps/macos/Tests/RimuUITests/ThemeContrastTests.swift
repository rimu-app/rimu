import XCTest

@testable import RimuUI

/// WCAG 2.x contrast maths for the tests (kept in the test target: the app does not need it).
enum Contrast {
    /// The relative luminance of a colour (WCAG 2.x), alpha ignored.
    ///
    /// - Parameter color: The colour.
    /// - Returns: 0 (black) ... 1 (white).
    static func luminance(_ color: ThemeColor) -> Double {
        func linear(_ channel: UInt8) -> Double {
            let value: Double = Double(channel) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    /// The contrast ratio of two colours.
    ///
    /// - Parameters:
    ///   - first: One colour.
    ///   - second: The other; the order does not matter.
    /// - Returns: 1 ... 21.
    static func ratio(_ first: ThemeColor, _ second: ThemeColor) -> Double {
        let a: Double = luminance(first)
        let b: Double = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// The contrast of the built-in themes' text, status and accent colours.
final class ThemeContrastTests: XCTestCase {
    /// The known ratios of black on white and equal colours.
    func testRatioMaths() {
        let black: ThemeColor = ThemeColor(rgba: 0x000000FF)
        let white: ThemeColor = ThemeColor(rgba: 0xFFFFFFFF)
        XCTAssertEqual(Contrast.ratio(black, white), 21, accuracy: 0.001)
        XCTAssertEqual(Contrast.ratio(white, black), 21, accuracy: 0.001)
        XCTAssertEqual(Contrast.ratio(white, white), 1, accuracy: 0.001)
        // #767676 on white is the classic 4.54:1.
        XCTAssertEqual(Contrast.ratio(ThemeColor(rgba: 0x767676FF), white), 4.54, accuracy: 0.01)
    }

    /// Text, status and accent pairs below AA, printed as a table (not asserted).
    func testPrintsPairsBelowAA() {
        let foregrounds: [(String, ThemeToken)] = [
            ("textPrimary", .textPrimary), ("textSecondary", .textSecondary), ("textTertiary", .textTertiary),
            ("textAccent", .textAccent), ("danger", .statusDanger), ("warning", .statusWarning),
            ("success", .statusSuccess),
        ]
        let backgrounds: [(String, ThemeToken)] = [
            ("window", .bgWindow), ("surface", .bgSurface), ("elevated", .bgElevated), ("selected", .bgSelected),
        ]
        var lines: [String] = []
        for theme in BuiltInThemes.all {
            for (mode, set) in [("light", theme.light), ("dark", theme.dark)] {
                for (foregroundName, foreground) in foregrounds {
                    for (backgroundName, background) in backgrounds {
                        let value: Double = Contrast.ratio(set[foreground], set[background])
                        if value < 4.5 {
                            lines.append(row(theme.name, mode, "\(foregroundName) on \(backgroundName)", value, "4.5"))
                        }
                    }
                }
                let onAccent: Double = Contrast.ratio(set[.textOnAccent], set[.accentDefault])
                if onAccent < 4.5 {
                    lines.append(row(theme.name, mode, "textOnAccent on accent", onAccent, "4.5"))
                }
            }
        }
        print("Contrast pairs below AA (theme, mode, pair, ratio, needed):")
        lines.forEach { print($0) }
        print("\(lines.count) pairs below 4.5:1")
    }

    /// Formats one table line.
    ///
    /// - Parameters:
    ///   - theme: The theme's name.
    ///   - mode: "light" or "dark".
    ///   - pair: What is on what.
    ///   - ratio: The contrast ratio.
    ///   - needed: The ratio AA asks for.
    /// - Returns: The line.
    private func row(_ theme: String, _ mode: String, _ pair: String, _ ratio: Double, _ needed: String) -> String {
        "\(theme) | \(mode) | \(pair) | \(String(format: "%.2f", ratio)) | \(needed)"
    }

    /// Regression guard: primary text reads at 4.5:1 on window, surface and elevated in every theme and mode.
    func testPrimaryTextMeetsAAOnMainSurfaces() {
        for theme in BuiltInThemes.all {
            for (mode, set) in [("light", theme.light), ("dark", theme.dark)] {
                for background in [ThemeToken.bgWindow, .bgSurface, .bgElevated] {
                    let value: Double = Contrast.ratio(set[.textPrimary], set[background])
                    XCTAssertGreaterThanOrEqual(value, 4.5, "\(theme.name) \(mode) textPrimary on \(background.rawValue)")
                }
            }
        }
    }
}
