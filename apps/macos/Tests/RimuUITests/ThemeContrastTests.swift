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

    /// One contrast target: a foreground token on background tokens.
    struct Target {
        /// The foreground.
        let foreground: ThemeToken
        /// The backgrounds it must stand against.
        let backgrounds: [ThemeToken]
        /// The lowest ratio allowed.
        let ratio: Double
    }

    /// bg/window, bg/surface and bg/elevated.
    static let mainSurfaces: [ThemeToken] = [.bgWindow, .bgSurface, .bgElevated]

    /// The accessibility targets (Figma "34 · Accessibility, visible fixes"),
    /// the same as `scripts/themes/contrast_fix.py audit` checks.
    static let targets: [Target] = [
        Target(foreground: .textTertiary, backgrounds: mainSurfaces + [.bgInset], ratio: 4.5),
        Target(
            foreground: .textSecondary, backgrounds: mainSurfaces + [.bgInset, .bgSelected, .bgSelectedAccent], ratio: 4.5),
        Target(foreground: .statusSuccess, backgrounds: mainSurfaces, ratio: 4.5),
        Target(foreground: .statusWarning, backgrounds: mainSurfaces, ratio: 4.5),
        Target(foreground: .statusDanger, backgrounds: mainSurfaces, ratio: 4.5),
        Target(foreground: .textAccent, backgrounds: mainSurfaces, ratio: 4.5),
        Target(foreground: .textOnAccent, backgrounds: [.accentButton], ratio: 4.5),
        Target(foreground: .borderControl, backgrounds: mainSurfaces, ratio: 3),
    ]

    /// Every pair of every built-in set that misses its target, one line each.
    ///
    /// - Returns: "theme | mode | pair | ratio | needed" lines; empty when all pass.
    static func misses() -> [String] {
        var lines: [String] = []
        for theme: Theme in BuiltInThemes.all {
            for (mode, set) in [("light", theme.light), ("dark", theme.dark)] {
                for target: Target in targets {
                    for background: ThemeToken in target.backgrounds {
                        let value: Double = Contrast.ratio(set[target.foreground], set[background])
                        if value < target.ratio {
                            lines.append(
                                "\(theme.name) | \(mode) | \(target.foreground.rawValue) \(set[target.foreground].hex) on "
                                    + "\(background.rawValue) \(set[background].hex) | \(String(format: "%.2f", value)) | "
                                    + "\(target.ratio)")
                        }
                    }
                }
            }
        }
        return lines
    }

    /// Every built-in set meets every target; a failure names theme, mode, pair and ratio.
    func testBuiltInSetsMeetTheAccessibilityTargets() {
        let lines: [String] = Self.misses()
        XCTAssertTrue(lines.isEmpty, "Pairs below target (theme | mode | pair | ratio | needed):\n" + lines.joined(separator: "\n"))
    }

    /// The targets cover every theme and mode: 6 themes, 2 modes, 26 pairs each.
    func testTargetsCoverEveryPair() {
        let pairs: Int = Self.targets.reduce(0) { $0 + $1.backgrounds.count }
        XCTAssertEqual(pairs, 26)
        XCTAssertEqual(BuiltInThemes.all.count, 6)
    }

    /// Every built-in set defines every token itself (from the generated table, not a fallback).
    func testEveryBuiltInSetDefinesEveryToken() {
        let tables: [(String, [ThemeToken: ThemeColor])] = [
            ("Arctic Light", BuiltInThemeData.arcticLight), ("Arctic Dark", BuiltInThemeData.arcticDark),
            ("Rimu Light", BuiltInThemeData.rimuLight), ("Rimu Dark", BuiltInThemeData.rimuDark),
            ("Solarized Light", BuiltInThemeData.solarizedLight), ("Solarized Dark", BuiltInThemeData.solarizedDark),
            ("Catppuccin Latte", BuiltInThemeData.catppuccinLight), ("Catppuccin Mocha", BuiltInThemeData.catppuccinDark),
            ("Monokai Light", BuiltInThemeData.monokaiLight), ("Monokai Dark", BuiltInThemeData.monokaiDark),
            ("Mono Light", BuiltInThemeData.monoLight), ("Mono Dark", BuiltInThemeData.monoDark),
        ]
        for (name, table) in tables {
            let missing: [String] = ThemeToken.allCases.filter { table[$0] == nil }.map(\.rawValue)
            XCTAssertEqual(missing, [], name)
        }
    }

    /// A row's faint text is text/tertiary, and text/secondary on a selection fill.
    func testFaintTextOnSelectionIsSecondary() {
        XCTAssertEqual(Palette.faintTextColor(isSelected: false), .textTertiary)
        XCTAssertEqual(Palette.faintTextColor(isSelected: true), .textSecondary)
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
