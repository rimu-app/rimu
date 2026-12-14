import XCTest

@testable import RimuUI

/// OKLab colour distance for the tests (kept in the test target: the app does not need it).
enum ColorDistance {
    /// A colour in OKLab (Björn Ottosson's matrices), alpha ignored.
    ///
    /// - Parameter color: The colour.
    /// - Returns: Lightness (0 ... 1), a and b.
    static func oklab(_ color: ThemeColor) -> (lightness: Double, a: Double, b: Double) {
        func linear(_ channel: UInt8) -> Double {
            let value: Double = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let red: Double = linear(color.red)
        let green: Double = linear(color.green)
        let blue: Double = linear(color.blue)
        let l: Double = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let m: Double = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let s: Double = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        return (
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    /// How far apart two colours look: the Euclidean distance in OKLab.
    ///
    /// - Parameters:
    ///   - first: One colour.
    ///   - second: The other; the order does not matter.
    /// - Returns: 0 for equal colours; black to white is 1.
    static func distance(_ first: ThemeColor, _ second: ThemeColor) -> Double {
        let a = oklab(first)
        let b = oklab(second)
        let lightness: Double = a.lightness - b.lightness
        let da: Double = a.a - b.a
        let db: Double = a.b - b.b
        return (lightness * lightness + da * da + db * db).squareRoot()
    }
}

/// An initials avatar's circle can be told from every fill it is drawn on,
/// in every built-in theme and mode: a selected row above all, where Mono's
/// avatar grey once equalled the selection fill and the circle was gone.
final class AvatarVisibilityTests: XCTestCase {
    /// The lowest OKLab distance between an avatar fill and a fill under it;
    /// the same number as `scripts/themes/avatar_fix.py`.
    static let minimumDistance: Double = 0.03

    /// The eight avatar fills.
    static let avatarFills: [ThemeToken] = [
        .avatarBlueBg, .avatarTealBg, .avatarGreenBg, .avatarAmberBg,
        .avatarCoralBg, .avatarPinkBg, .avatarVioletBg, .avatarSlateBg,
    ]

    /// What an avatar is drawn on: the list (bg/window), the reading pane
    /// (bg/surface), the suggestions popover (bg/elevated), a row under the
    /// pointer (bg/hover) and a selected row (bg/selected).
    static let fillsUnderAvatars: [ThemeToken] = [.bgWindow, .bgSurface, .bgElevated, .bgHover, .bgSelected]

    /// Every avatar fill of every built-in set that is too close to a fill under it, one line each.
    ///
    /// - Returns: "theme | mode | avatar on fill | distance" lines; empty when all pass.
    static func misses() -> [String] {
        var lines: [String] = []
        for theme: Theme in BuiltInThemes.all {
            for (mode, set) in [("light", theme.light), ("dark", theme.dark)] {
                for avatar: ThemeToken in avatarFills {
                    for under: ThemeToken in fillsUnderAvatars {
                        let value: Double = ColorDistance.distance(set[avatar], set[under])
                        if value < minimumDistance {
                            lines.append(
                                "\(theme.name) | \(mode) | \(avatar.rawValue) \(set[avatar].hex) on "
                                    + "\(under.rawValue) \(set[under].hex) | \(String(format: "%.3f", value))")
                        }
                    }
                }
            }
        }
        return lines
    }

    /// The known distances: equal colours, black to white, and the pair from the bug report.
    func testDistanceMaths() {
        let black: ThemeColor = ThemeColor(rgba: 0x000000FF)
        let white: ThemeColor = ThemeColor(rgba: 0xFFFFFFFF)
        XCTAssertEqual(ColorDistance.distance(white, white), 0, accuracy: 0.0001)
        XCTAssertEqual(ColorDistance.distance(black, white), 1, accuracy: 0.001)
        XCTAssertEqual(ColorDistance.distance(white, black), 1, accuracy: 0.001)
        // Mono Light before the fix: the avatar grey on the selected row.
        XCTAssertLessThan(ColorDistance.distance(ThemeColor(rgba: 0xE4E4E4FF), ThemeColor(rgba: 0xE3E3E3FF)), 0.005)
    }

    /// Every avatar fill stands at least `minimumDistance` from every fill under it.
    func testAvatarFillsStandOutFromEveryFillUnderThem() {
        let lines: [String] = Self.misses()
        XCTAssertTrue(
            lines.isEmpty, "Avatar fills too close (theme | mode | pair | distance):\n" + lines.joined(separator: "\n"))
    }

    /// Mono's one avatar grey is the approved one: #D4D4D4 in light, #404040 in dark, for all eight colours.
    func testMonoAvatarGrey() {
        for avatar: ThemeToken in Self.avatarFills {
            XCTAssertEqual(BuiltInThemeData.monoLight[avatar], ThemeColor(rgba: 0xD4D4D4FF), avatar.rawValue)
            XCTAssertEqual(BuiltInThemeData.monoDark[avatar], ThemeColor(rgba: 0x404040FF), avatar.rawValue)
        }
    }

    /// The eight fills are all of the avatar fill tokens.
    func testEveryAvatarFillIsChecked() {
        let all: [ThemeToken] = ThemeToken.allCases.filter { $0.rawValue.hasPrefix("avatar/") && $0.rawValue.hasSuffix("-bg") }
        XCTAssertEqual(Set(Self.avatarFills), Set(all))
        XCTAssertEqual(Self.avatarFills.count, 8)
    }
}
