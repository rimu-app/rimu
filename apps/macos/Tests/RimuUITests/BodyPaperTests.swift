import XCTest

@testable import RimuUI

/// Which bodies are darkened or go on the light paper card, and that their heights are kept apart.
final class BodyPaperTests: XCTestCase {
    /// Every set kind, verdict and darkening choice has its expected
    /// treatment: light-only mail in a dark set is darkened, or on paper with
    /// darkening off; everything else is shown as it is.
    func testTreatmentOfEverySetVerdictAndDarkeningChoice() {
        for scheme: ReadingAppearance in ReadingAppearance.allCases {
            let set: ColorSet = BuiltInThemes.solarized.set(for: scheme)
            for needsLightPaper: Bool in [false, true] {
                for darkening: Bool in [false, true] {
                    let expected: BodyTreatment
                    switch scheme {
                    case .light:
                        expected = .asIs
                    case .dark:
                        expected = needsLightPaper ? (darkening ? .darkened : .paper) : .asIs
                    }
                    let treatment: BodyTreatment = BodyPaper.treatment(
                        activeSet: set, needsLightPaper: needsLightPaper, darkening: darkening)
                    XCTAssertEqual(treatment, expected, "\(scheme), needsLightPaper \(needsLightPaper), darkening \(darkening)")
                    XCTAssertEqual(
                        BodyPaper.usesPaper(activeSet: set, needsLightPaper: needsLightPaper, darkening: darkening),
                        expected == .paper)
                }
            }
        }
    }

    /// A body is darkened only with the setting on and no "Show Original" for the message.
    func testDarkeningNeedsTheSettingAndNoOriginalChoice() {
        XCTAssertTrue(BodyPaper.darkening(setting: true))
        XCTAssertFalse(BodyPaper.darkening(setting: false))
        XCTAssertTrue(BodyPaper.darkening(setting: true, showsOriginal: false))
        XCTAssertFalse(BodyPaper.darkening(setting: true, showsOriginal: true))
        XCTAssertFalse(BodyPaper.darkening(setting: false, showsOriginal: false))
        XCTAssertFalse(BodyPaper.darkening(setting: false, showsOriginal: true))
    }

    /// With the setting off, light-only mail goes on the paper card everywhere
    /// in a dark set, whatever a message's own choice was.
    func testSettingOffMeansThePaperCard() {
        let dark: ColorSet = BuiltInThemes.arctic.dark
        for showsOriginal: Bool in [false, true] {
            let darkening: Bool = BodyPaper.darkening(setting: false, showsOriginal: showsOriginal)
            XCTAssertEqual(BodyPaper.treatment(activeSet: dark, needsLightPaper: true, darkening: darkening), .paper)
            XCTAssertEqual(BodyPaper.treatment(activeSet: dark, needsLightPaper: false, darkening: darkening), .asIs)
            XCTAssertEqual(
                BodyPaper.treatment(activeSet: BuiltInThemes.arctic.light, needsLightPaper: true, darkening: darkening), .asIs)
        }
    }

    /// The per-message choice: "Show Original" puts that message on the
    /// paper card, "Show Darkened" darkens it again; other messages are not
    /// affected and nothing outlives the object.
    @MainActor
    func testShowOriginalIsPerMessage() {
        let dark: ColorSet = BuiltInThemes.arctic.dark
        let choices: OriginalChoices = OriginalChoices()
        /// The treatment of a light-only message under the choices so far.
        func treatment(_ id: UInt64) -> BodyTreatment {
            BodyPaper.treatment(
                activeSet: dark, needsLightPaper: true,
                darkening: BodyPaper.darkening(setting: true, showsOriginal: choices.showsOriginal(id)))
        }
        XCTAssertFalse(choices.showsOriginal(7))
        XCTAssertEqual(treatment(7), .darkened, "darkened by default")
        choices.toggle(7)
        XCTAssertTrue(choices.showsOriginal(7))
        XCTAssertEqual(treatment(7), .paper)
        XCTAssertEqual(treatment(8), .darkened, "another message keeps its own state")
        choices.toggle(7)
        XCTAssertEqual(treatment(7), .darkened)
        XCTAssertEqual(choices.messageIDs, [])
        XCTAssertFalse(OriginalChoices().showsOriginal(7), "a new run starts darkened")
    }

    /// The button is offered exactly where the body would be darkened with
    /// the setting as it is: light-only HTML, a dark set, the setting on. It
    /// stays while the original is shown, so it can be pressed again.
    func testShowOriginalButtonVisibility() {
        for scheme: ReadingAppearance in ReadingAppearance.allCases {
            let set: ColorSet = BuiltInThemes.arctic.set(for: scheme)
            for needsLightPaper: Bool in [false, true] {
                for setting: Bool in [false, true] {
                    let expected: Bool
                    switch scheme {
                    case .light:
                        expected = false
                    case .dark:
                        expected = needsLightPaper && setting
                    }
                    XCTAssertEqual(
                        BodyPaper.offersOriginal(activeSet: set, needsLightPaper: needsLightPaper, setting: setting), expected,
                        "\(scheme), needsLightPaper \(needsLightPaper), setting \(setting)")
                }
            }
        }
        XCTAssertEqual(BodyPaper.toggleTitle(showsOriginal: false), "Show Original")
        XCTAssertEqual(BodyPaper.toggleTitle(showsOriginal: true), "Show Darkened")
    }

    /// "Darken light emails" is on by default and the choice is kept.
    @MainActor
    func testDarkenLightEmailsSetting() {
        let store: MemoryPreferences = MemoryPreferences()
        let first: AppearanceSettings = AppearanceSettings(store: store)
        XCTAssertTrue(first.darkensLightEmails)
        first.darkensLightEmails = false
        XCTAssertFalse(AppearanceSettings(store: store).darkensLightEmails)
        XCTAssertTrue(AppearanceSettings(store: MemoryPreferences()).darkensLightEmails)
    }

    /// The contrast icon is in the set as Figma draws it: a facet for the right half and the lines.
    func testContrastIcon() {
        let geometry: IconGeometry = Icon.contrast.geometry
        XCTAssertEqual(Icon.contrast.rawValue, "contrast")
        XCTAssertEqual(geometry.facet?.x, 8)
        XCTAssertEqual(geometry.facet?.y, 2.5)
        XCTAssertEqual(geometry.lines.x, 2.5)
        XCTAssertEqual(geometry.lines.y, 2.5)
        XCTAssertEqual(geometry.lines.paths.count, 1)
        XCTAssertTrue(geometry.lines.paths[0].hasSuffix("M 5.5 0 L 5.5 11"), "the vertical centre line")
    }

    /// A darkened body is mapped onto the surface colour of the active set.
    func testPaneColourIsTheSurface() {
        XCTAssertEqual(BodyPaper.paneColor(in: BuiltInThemes.arctic.dark), BuiltInThemes.arctic.dark[.bgSurface])
    }

    /// Every treatment has its own height key, and the key says which it is.
    @MainActor
    func testEveryTreatmentHasItsOwnHeightKey() {
        var keys: Set<BodyHeightCache.Key> = []
        for treatment: BodyTreatment in BodyTreatment.allCases {
            let key: BodyHeightCache.Key = BodyHeightCache.Key(messageID: 1, document: "<p>x</p>", treatment: treatment)
            keys.insert(key)
            switch treatment {
            case .asIs:
                XCTAssertEqual(key, BodyHeightCache.Key(messageID: 1, document: "<p>x</p>"))
            case .darkened:
                XCTAssertTrue(key.darkened)
                XCTAssertFalse(key.onPaper)
            case .paper:
                XCTAssertTrue(key.onPaper)
                XCTAssertFalse(key.darkened)
            }
        }
        XCTAssertEqual(keys.count, BodyTreatment.allCases.count)
    }

    /// A dark-only theme file uses its dark set in Light mode too, so its
    /// light-only HTML is darkened there, or goes on paper with darkening off.
    func testDarkOnlyThemeTreatsLightOnlyMailInLightMode() throws {
        let data: Data = Data(##"{"rimu_theme":1,"name":"Night","dark":{"bg/window":"#000000"}}"##.utf8)
        let theme: Theme = try ThemeFile.parse(data, origin: .builtIn)
        let set: ColorSet = ThemeResolution.activeSet(mode: .light, theme: theme, systemAppearance: .light)
        XCTAssertEqual(BodyPaper.treatment(activeSet: set, needsLightPaper: true, darkening: true), .darkened)
        XCTAssertTrue(BodyPaper.usesPaper(activeSet: set, needsLightPaper: true, darkening: false))
        XCTAssertFalse(BodyPaper.usesPaper(activeSet: BuiltInThemes.arctic.light, needsLightPaper: true, darkening: false))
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
