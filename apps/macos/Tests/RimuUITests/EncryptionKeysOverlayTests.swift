import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Where the list of keys under the lock goes (`EncryptionKeysHanging`).
@MainActor
final class EncryptionKeysOverlayTests: XCTestCase {
    /// The lock of a compose window.
    private let compose: EncryptionKeysHanging = EncryptionKeysHanging(edge: .leading, outset: 12, iconHeight: 14)
    /// The lock of the quick reply.
    private let quick: EncryptionKeysHanging = EncryptionKeysHanging(edge: .trailing, outset: 12, iconHeight: 16)
    /// The smallest compose window.
    private let window: CGSize = CGSize(width: 640, height: 420)

    /// With room for all of it the card hangs as designed: 8 under the icon,
    /// its edge 12 past the lock's, whatever ground the lock has around its icon.
    func testItHangsFromTheLock() {
        let size: CGSize = CGSize(width: 352, height: 130)
        XCTAssertEqual(
            compose.frame(of: size, under: CGRect(x: 260, y: 62, width: 14, height: 14), in: window),
            CGRect(x: 248, y: 84, width: 352, height: 130))
        XCTAssertEqual(
            compose.frame(of: size, under: CGRect(x: 260, y: 60, width: 20, height: 18), in: window),
            CGRect(x: 248, y: 82, width: 352, height: 130))
        XCTAssertEqual(
            quick.frame(of: size, under: CGRect(x: 572, y: 100, width: 16, height: 16), in: window),
            CGRect(x: 248, y: 124, width: 352, height: 130))
    }

    /// It stays 8 inside both sides.
    func testItMovesSidewaysIntoTheArea() {
        let size: CGSize = CGSize(width: 352, height: 130)
        XCTAssertEqual(
            compose.frame(of: size, under: CGRect(x: 560, y: 62, width: 14, height: 14), in: window).maxX, 632)
        XCTAssertEqual(
            quick.frame(of: size, under: CGRect(x: 312, y: 62, width: 16, height: 16), in: CGSize(width: 380, height: 420)).minX, 8)
    }

    /// It is no higher than the room under the lock, and goes over the lock
    /// only when there is more room there.
    func testItIsNoHigherThanTheRoom() {
        let size: CGSize = CGSize(width: 352, height: 500)
        XCTAssertEqual(
            compose.frame(of: size, under: CGRect(x: 260, y: 62, width: 14, height: 14), in: window),
            CGRect(x: 248, y: 84, width: 352, height: 328))
        XCTAssertEqual(
            quick.frame(of: size, under: CGRect(x: 572, y: 300, width: 16, height: 16), in: window),
            CGRect(x: 248, y: 8, width: 352, height: 284))
    }

    /// The least height is that of the card for one person.
    func testTheLeastHeightShowsOnePerson() {
        let person: RecipientCheck = RecipientCheck(
            address: "bo@example.test", key: .pgp(fingerprint: "41C7D0B39E158F2A", origin: .file, since: nil, isNew: false))
        let card: EncryptionKeysPopover = EncryptionKeysPopover(kind: .pgp, people: [person], name: { $0 })
        XCTAssertEqual(NSHostingView(rootView: card).fittingSize.height, EncryptionKeysPopover.leastHeight, accuracy: 0.5)
    }
}
