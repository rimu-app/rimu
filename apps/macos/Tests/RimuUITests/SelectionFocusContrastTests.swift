import SwiftUI
import XCTest

@testable import RimuUI

/// The selection check, the keyboard focus outline and Increase Contrast
/// (Figma "Selection and keyboard focus" and "Increase Contrast").
@MainActor
final class SelectionFocusContrastTests: XCTestCase {
    // MARK: - The check in place of the avatar

    /// A single selected row and rows outside a selection keep their avatar;
    /// rows in a multiple selection show the check; rows without an avatar show neither.
    func testLeadingMarkForEverySelectionState() {
        // Nothing selected beyond the cursor (a single selection, or none).
        XCTAssertEqual(RowLook.leading(hasAvatar: true, inSelection: false, selecting: false), .avatar)
        // `inSelection` without an active multiple selection cannot happen, but keeps the avatar.
        XCTAssertEqual(RowLook.leading(hasAvatar: true, inSelection: true, selecting: false), .avatar)
        // A multiple selection: rows in it show the check, the others their avatar.
        XCTAssertEqual(RowLook.leading(hasAvatar: true, inSelection: true, selecting: true), .check)
        XCTAssertEqual(RowLook.leading(hasAvatar: true, inSelection: false, selecting: true), .avatar)
        // No avatar shown (avatars off, search results): nothing to replace.
        for inSelection in [false, true] {
            for selecting in [false, true] {
                XCTAssertEqual(RowLook.leading(hasAvatar: false, inSelection: inSelection, selecting: selecting), RowLook.Leading.none)
            }
        }
    }

    // MARK: - The outline

    /// Every combination of current row, list focus and Increase Contrast.
    func testOutlineForEveryCase() {
        let cases: [(isCursor: Bool, listFocused: Bool, increased: Bool, expected: RowLook.Outline?)] = [
            (true, true, false, RowLook.Outline(color: .accent, width: 2)),
            (true, false, false, RowLook.Outline(color: .borderControl, width: 1)),
            (true, true, true, RowLook.Outline(color: .textPrimary, width: 2)),
            (true, false, true, RowLook.Outline(color: .textPrimary, width: 1)),
            (false, true, true, RowLook.Outline(color: .borderControl, width: 1)),
            (false, false, true, RowLook.Outline(color: .borderControl, width: 1)),
            (false, true, false, nil),
            (false, false, false, nil),
        ]
        XCTAssertEqual(cases.count, 8)
        for item in cases {
            XCTAssertEqual(
                RowLook.outline(isCursor: item.isCursor, listFocused: item.listFocused, increasedContrast: item.increased),
                item.expected, "cursor \(item.isCursor), focused \(item.listFocused), contrast \(item.increased)")
        }
    }

    /// The outline takes no part in the layout: no row changes size or moves its content for it.
    func testOutlineInset() {
        XCTAssertEqual(RowLook.inset(nil), 0)
        XCTAssertEqual(RowLook.inset(.focusRing), 0)
        XCTAssertEqual(RowLook.inset(.control), 0)
        XCTAssertEqual(MessageRowView.SlotLayout.leading(outlineWidth: RowLook.inset(.focusRing)), 6)
    }

    // MARK: - Increase Contrast

    /// Faint text takes the medium colour and medium text the main one, one
    /// step each; every other colour stays, and nothing moves with it off.
    func testRemapUnderIncreasedContrast() {
        XCTAssertEqual(DisplayContrast.resolved(.textTertiary, increased: true), .textSecondary)
        XCTAssertEqual(DisplayContrast.resolved(.textSecondary, increased: true), .textPrimary)
        for color in PaletteColor.allCases {
            XCTAssertEqual(DisplayContrast.resolved(color, increased: false), color)
            if color != .textTertiary && color != .textSecondary {
                XCTAssertEqual(DisplayContrast.resolved(color, increased: true), color)
            }
        }
    }

    /// A row's faint text is text/secondary on every row with Increase Contrast
    /// (the selected row's stays text/secondary, as in the mock).
    func testFaintTextUnderIncreasedContrast() {
        XCTAssertEqual(Palette.faintTextColor(isSelected: false, increasedContrast: true), .textSecondary)
        XCTAssertEqual(Palette.faintTextColor(isSelected: true, increasedContrast: true), .textSecondary)
        XCTAssertEqual(Palette.faintTextColor(isSelected: false, increasedContrast: false), .textTertiary)
    }

    /// The flag can be set and pinned without the system setting.
    func testInjectedFlag() {
        let contrast: DisplayContrast = DisplayContrast(isIncreased: false)
        contrast.apply(true)
        XCTAssertTrue(contrast.isIncreased)
        contrast.pin(false)
        XCTAssertFalse(contrast.isIncreased)
        contrast.apply(true)
        XCTAssertFalse(contrast.isIncreased, "a pinned value ignores the system")
        XCTAssertFalse(DisplayContrast.shared.isIncreased, "tests never follow the Mac's setting")
    }

    /// Under Increase Contrast every built-in set still meets the targets of
    /// the colours it remaps: what text/tertiary and text/secondary resolve to
    /// reads at 4.5:1 on their backgrounds, faint text on the selection fill at
    /// 4.5:1, and the current row's text/primary outline at 3:1 on the window
    /// and selection fills.
    func testRemappedColoursMeetTheTargetsInEveryBuiltInTheme() {
        var misses: [String] = []
        /// Record a pair below its ratio.
        func check(_ set: ColorSet, _ name: String, _ foreground: PaletteColor, on background: ThemeToken, _ ratio: Double) {
            let token: ThemeToken = DisplayContrast.resolved(foreground, increased: true).token
            let value: Double = Contrast.ratio(set[token], set[background])
            if value < ratio {
                misses.append("\(name) \(token.rawValue) on \(background.rawValue): \(String(format: "%.2f", value)) < \(ratio)")
            }
        }
        for theme in BuiltInThemes.all {
            for (mode, set) in [("light", theme.light), ("dark", theme.dark)] {
                let name: String = "\(theme.name) \(mode)"
                for target in ThemeContrastTests.targets {
                    let foreground: PaletteColor? =
                        target.foreground == .textTertiary ? .textTertiary : target.foreground == .textSecondary ? .textSecondary : nil
                    guard let foreground else { continue }
                    for background in target.backgrounds {
                        check(set, name, foreground, on: background, target.ratio)
                    }
                }
                let faint: PaletteColor = Palette.faintTextColor(isSelected: true, increasedContrast: true)
                let faintValue: Double = Contrast.ratio(set[faint.token], set[.bgSelected])
                if faintValue < 4.5 {
                    misses.append("\(name) faint text on bgSelected: \(String(format: "%.2f", faintValue))")
                }
                for background in [ThemeToken.bgWindow, .bgSelected] {
                    let value: Double = Contrast.ratio(set[RowLook.Outline.contrastRing.color.token], set[background])
                    if value < 3 {
                        misses.append("\(name) outline on \(background.rawValue): \(String(format: "%.2f", value))")
                    }
                }
            }
        }
        XCTAssertEqual(misses, [])
    }

    /// Buttons of every kind get the 1 pt text/primary outline with Increase
    /// Contrast; without it only Secondary and a disabled Primary have one, in border/control.
    func testButtonOutlineUnderIncreasedContrast() {
        for kind in [RimuButton.Kind.primary, .secondary, .ghost] {
            for enabled in [true, false] {
                let style: RimuButton.Style = RimuButton.Style(
                    kind: kind, isSelected: false, isEnabled: enabled, increasedContrast: true)
                XCTAssertTrue(style.hasBorder, "\(kind) enabled \(enabled)")
                XCTAssertEqual(style.border, .textPrimary)
            }
        }
        XCTAssertFalse(RimuButton.Style(kind: .primary, isSelected: false).hasBorder)
        XCTAssertTrue(RimuButton.Style(kind: .secondary, isSelected: false).hasBorder)
        XCTAssertFalse(RimuButton.Style(kind: .ghost, isSelected: false).hasBorder)
        XCTAssertEqual(RimuButton.Style(kind: .secondary, isSelected: false).border, .borderControl)
    }

    /// The switch's track gets a text/primary outline only with Increase Contrast.
    func testToggleOutline() {
        XCTAssertEqual(RimuToggle.outline(increasedContrast: true), .textPrimary)
        XCTAssertNil(RimuToggle.outline(increasedContrast: false))
    }

    // MARK: - Theme cards

    /// The focus ring stands 3 outside the 112×68 preview (118×74), 2 wide, radius 9.
    func testThemeCardFocusRingGeometry() {
        XCTAssertEqual(ThemePreview.size.width + 2 * ThemeCard.FocusRing.outset, 118)
        XCTAssertEqual(ThemePreview.size.height + 2 * ThemeCard.FocusRing.outset, 74)
        XCTAssertEqual(ThemeCard.FocusRing.width, 2)
        XCTAssertEqual(ThemeCard.FocusRing.cornerRadius, 9)
    }

    /// The snapshot hooks act only in a snapshot run.
    func testSnapshotHooksNeedASnapshotRun() {
        XCTAssertFalse(DevSnapshot.focusesThemeCard(environment: ["RIMU_SNAPSHOT_THEME_FOCUS": "1"]))
        XCTAssertTrue(
            DevSnapshot.focusesThemeCard(environment: ["RIMU_SNAPSHOT_THEME_FOCUS": "1", "RIMU_SNAPSHOT_DIR": "/tmp/x"]))
        DevSnapshot.seedContrast(environment: ["RIMU_SNAPSHOT_INCREASE_CONTRAST": "1"])
        XCTAssertFalse(DisplayContrast.shared.isIncreased)
    }
}
