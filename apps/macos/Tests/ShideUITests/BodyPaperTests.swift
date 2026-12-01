import XCTest

@testable import ShideUI

/// Which bodies go on the light paper card, and that their heights are kept apart.
final class BodyPaperTests: XCTestCase {
    /// Every set kind and verdict pair has its expected answer.
    func testPaperOnlyOnADarkSetForLightOnlyMail() {
        for scheme: ReadingAppearance in ReadingAppearance.allCases {
            let set: ColorSet = BuiltInThemes.solarized.set(for: scheme)
            for needsLightPaper: Bool in [false, true] {
                let expected: Bool
                switch scheme {
                case .light:
                    expected = false
                case .dark:
                    expected = needsLightPaper
                }
                XCTAssertEqual(
                    BodyPaper.usesPaper(activeSet: set, needsLightPaper: needsLightPaper), expected,
                    "\(scheme), needsLightPaper \(needsLightPaper)")
            }
        }
    }

    /// A dark-only theme file uses its dark set in Light mode too, so its light-only HTML goes on paper.
    func testDarkOnlyThemePutsLightOnlyMailOnPaperInLightMode() throws {
        let data: Data = Data(##"{"shide_theme":1,"name":"Night","dark":{"bg/window":"#000000"}}"##.utf8)
        let theme: Theme = try ThemeFile.parse(data, origin: .builtIn)
        let set: ColorSet = ThemeResolution.activeSet(mode: .light, theme: theme, systemAppearance: .light)
        XCTAssertTrue(BodyPaper.usesPaper(activeSet: set, needsLightPaper: true))
        XCTAssertFalse(BodyPaper.usesPaper(activeSet: BuiltInThemes.arctic.light, needsLightPaper: true))
    }

    /// The card's measurements follow the Figma "HTML paper" frame.
    func testCardMeasurementsFollowFigma() {
        XCTAssertEqual(BodyPaper.cornerRadius, 8)
        XCTAssertEqual(BodyPaper.verticalPadding, 20)
        XCTAssertEqual(BodyPaper.horizontalPadding, 24)
        XCTAssertEqual(Int((255 * (1 - BodyPaper.dimming)).rounded()), 0xE6, "white dims to #E6E6E6")
    }

    /// A body on paper is narrower, so its measured height is kept apart from the plain one.
    @MainActor
    func testHeightsOnPaperAreCachedSeparately() {
        let cache: BodyHeightCache = BodyHeightCache(limit: 4)
        let plain: BodyHeightCache.Key = BodyHeightCache.Key(messageID: 1, document: "<p>x</p>", onPaper: false)
        let paper: BodyHeightCache.Key = BodyHeightCache.Key(messageID: 1, document: "<p>x</p>", onPaper: true)
        XCTAssertNotEqual(plain, paper)
        cache.store(100, for: plain)
        cache.store(140, for: paper)
        XCTAssertEqual(cache.height(for: plain), 100)
        XCTAssertEqual(cache.height(for: paper), 140)
    }
}
