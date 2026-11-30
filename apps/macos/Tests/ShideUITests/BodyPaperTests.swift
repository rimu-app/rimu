import XCTest

@testable import ShideUI

/// Which bodies go on the light paper card, and that their heights are kept apart.
final class BodyPaperTests: XCTestCase {
    /// Every appearance and verdict pair has its expected answer.
    func testPaperOnlyInDarkForLightOnlyMail() {
        for appearance: ReadingAppearance in ReadingAppearance.allCases {
            for needsLightPaper: Bool in [false, true] {
                let expected: Bool
                switch appearance {
                case .light:
                    expected = false
                case .dark:
                    expected = needsLightPaper
                }
                XCTAssertEqual(
                    BodyPaper.usesPaper(appearance: appearance, needsLightPaper: needsLightPaper), expected,
                    "\(appearance), needsLightPaper \(needsLightPaper)")
            }
        }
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
