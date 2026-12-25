import SwiftUI
import XCTest

@testable import RimuUI

/// The in-app mark: the rimu crown of the app icon, drawn from the same outline.
@MainActor
final class RimuMarkTests: XCTestCase {
    /// The crown sits in the 48 pt box where the Figma component "Rimu mark" has it.
    func testTheCrownMatchesTheFigmaComponent() {
        let bounds: CGRect = RimuMark.crown(size: 48).boundingRect
        XCTAssertEqual(bounds.minX, 9.55, accuracy: 0.05)
        XCTAssertEqual(bounds.minY, 5.45, accuracy: 0.05)
        XCTAssertEqual(bounds.width, 28.47, accuracy: 0.05)
        XCTAssertEqual(bounds.height, 36.32, accuracy: 0.05)
    }

    /// Other sizes are the same drawing scaled, and stay inside their box.
    func testTheCrownScalesWithItsBox() {
        for size: CGFloat in [40, 56] {
            let bounds: CGRect = RimuMark.crown(size: size).boundingRect
            XCTAssertFalse(bounds.isEmpty)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: size, height: size).contains(bounds), "\(size)")
            XCTAssertEqual(bounds.width, 28.47 * size / 48, accuracy: 0.1)
        }
    }

    /// The outline is the app icon's own: the path data of `Crown.svg`, unchanged.
    func testTheOutlineIsTheAppIconsCrown() throws {
        let svg: URL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Packaging/Rimu.icon/Assets/Crown.svg")
        let text: String = try String(contentsOf: svg, encoding: .utf8)
        let squeezed: (String) -> String = { $0.split(separator: " ").joined(separator: " ") }
        XCTAssertTrue(squeezed(text).contains(squeezed(RimuMark.crownData)))
    }
}
