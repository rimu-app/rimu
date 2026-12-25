import SwiftUI
import XCTest

@testable import RimuUI

/// The Reduce Motion helper and the recipient chip's accessibility label.
@MainActor
final class MotionTests: XCTestCase {
    /// With Reduce Motion off the base animation is kept; on, there is none.
    func testAnimationFollowsReduceMotion() {
        let base: Animation = .easeOut(duration: 0.15)
        XCTAssertEqual(Motion.animation(base, reduce: false), base)
        XCTAssertNil(Motion.animation(base, reduce: true))
    }

    /// A chip's label is its name; an invalid entry says so.
    func testRecipientChipAccessibilityLabel() {
        let valid: RecipientChip = RecipientChip(entry: "a@b.co", label: "Ann", isValid: true)
        let invalid: RecipientChip = RecipientChip(entry: "nope", label: "nope", isValid: false)
        XCTAssertEqual(RecipientChipView.accessibilityLabel(for: valid), "Ann")
        XCTAssertEqual(RecipientChipView.accessibilityLabel(for: invalid), "nope, invalid address")
    }
}
