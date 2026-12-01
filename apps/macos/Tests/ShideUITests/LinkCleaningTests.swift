import Foundation
import XCTest

@testable import ShideUI

/// Clicked links lose their tracking parameters before they open.
@MainActor
final class LinkCleaningTests: XCTestCase {
    /// The core's cleaner removes only known tracking parameters.
    func testTheCoreCleanerRemovesTrackingParameters() throws {
        let tagged: URL = try XCTUnwrap(URL(string: "https://shop.example/p?utm_source=news&id=42&fbclid=x#top"))
        XCTAssertEqual(LinkCleaner.clean(tagged).absoluteString, "https://shop.example/p?id=42#top")
        for text in ["https://shop.example/p?id=42", "mailto:anna@example.com?subject=utm_source"] {
            let url: URL = try XCTUnwrap(URL(string: text))
            XCTAssertEqual(LinkCleaner.clean(url), url, text)
        }
    }

    /// The guard opens the cleaned link, not the clicked one.
    func testTheGuardOpensTheCleanedLink() throws {
        var opened: [URL] = []
        let clicked: URL = try XCTUnwrap(URL(string: "https://a.example/?utm_campaign=x"))
        let clean: URL = try XCTUnwrap(URL(string: "https://a.example/"))
        let guardian: NavigationGuard = NavigationGuard(
            openExternally: { opened.append($0) }, cleanLink: { $0 == clicked ? clean : $0 })
        guardian.openClickedLink(clicked)
        XCTAssertEqual(opened, [clean])
    }
}
