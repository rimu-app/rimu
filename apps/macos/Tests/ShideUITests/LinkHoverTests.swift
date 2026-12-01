import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// The link destination label (Figma 201:24158): its text, its middle
/// truncation and when it shows.
@MainActor
final class LinkHoverTests: XCTestCase {
    /// A cleaner that removes nothing.
    private let keep: (String) -> CleanedLink = { CleanedLink(url: $0, removed: []) }

    /// The address loses its scheme; only web links get a label.
    func testTextWithoutScheme() {
        XCTAssertEqual(
            LinkDestination.make(href: "https://northside.example/shop/winter-roast", clean: keep),
            LinkDestination(text: "northside.example/shop/winter-roast", trackingRemoved: false))
        XCTAssertEqual(
            LinkDestination.make(href: "http://a.example/?q=1", clean: keep)?.text, "a.example/?q=1")
        for other in ["mailto:anna@example.com", "about:blank#top", "shide-cid:logo", "javascript:alert(1)", "", "https://"] {
            XCTAssertNil(LinkDestination.make(href: other, clean: keep), other)
        }
    }

    /// With tracking parameters, the cleaned address and "tracking removed"
    /// (through the core's real cleaner).
    func testTrackingRemoved() {
        let destination: LinkDestination? = LinkDestination.make(
            href: "https://northside.example/shop/winter-roast?utm_source=news&utm_campaign=w", clean: { cleanLink(url: $0) })
        XCTAssertEqual(destination, LinkDestination(text: "northside.example/shop/winter-roast", trackingRemoved: true))
        XCTAssertEqual(
            LinkDestination.make(href: "https://shop.example/p?id=42", clean: { cleanLink(url: $0) })?.trackingRemoved, false)
    }

    /// Short text stays as it is.
    func testShortTextIsKept() {
        XCTAssertEqual(LinkDestinationText.truncate("northside.example/shop/winter-roast") { $0.count <= 60 },
            "northside.example/shop/winter-roast")
    }

    /// The host and the end of the path stay; leading segments fill what is left.
    func testMiddleTruncationKeepsHostAndPathEnd() {
        let long: String = "northside.example/shop/collections/winter/2026/blends/winter-roast-250g"
        let cut: String = LinkDestinationText.truncate(long) { $0.count <= 54 }
        XCTAssertEqual(cut, "northside.example/shop/collections/…/winter-roast-250g")
        XCTAssertEqual(
            LinkDestinationText.truncate(long) { $0.count <= 40 }, "northside.example/…/winter-roast-250g")
        // Room for more trailing segments once no leading one fits.
        XCTAssertEqual(
            LinkDestinationText.truncate("a.example/very-long-segment-here/x/y/z") { $0.count <= 18 }, "a.example/…/x/y/z")
    }

    /// When even "host/…/last" is too wide, the host and the end of the address stay.
    func testLongLastSegment() {
        let cut: String = LinkDestinationText.truncate("a.example/p/abcdefghijklmnopqrstuvwxyz") { $0.count <= 20 }
        XCTAssertEqual(cut, "a.example/…rstuvwxyz")
        XCTAssertEqual(LinkDestinationText.truncate("a.example/abcdefghijklmnopqrstuvwxyz") { $0.count <= 15 }, "a.example/…wxyz")
    }

    /// A host too wide on its own: the start and end of the text.
    func testHostTooWide() {
        let cut: String = LinkDestinationText.truncate("averyveryverylonghostname.example/x") { $0.count <= 11 }
        XCTAssertEqual(cut, "avery…ple/x")
        XCTAssertEqual(LinkDestinationText.truncate("abcdef") { $0.count <= 1 }, "…")
    }

    /// The label shows after the delay, hides at once, and switches between
    /// links without a new wait.
    func testShowsAfterTheDelayAndHidesAtOnce() async throws {
        let hover: LinkHoverModel = LinkHoverModel(delay: .milliseconds(150), clean: keep)
        hover.report("https://a.example/one")
        XCTAssertNil(hover.shown, "not before the delay")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(hover.shown?.text, "a.example/one")
        hover.report("https://a.example/two")
        XCTAssertEqual(hover.shown?.text, "a.example/two", "moving between links")
        hover.report(nil)
        XCTAssertNil(hover.shown)
    }

    /// Leaving before the delay ends shows nothing; a non-web link hides the label.
    func testLeavingEarlyShowsNothing() async throws {
        let hover: LinkHoverModel = LinkHoverModel(delay: .milliseconds(150), clean: keep)
        hover.report("https://a.example/one")
        hover.report(nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(hover.shown)
        hover.showNow("https://a.example/one")
        hover.report("mailto:anna@example.com")
        XCTAssertNil(hover.shown)
        hover.showNow("https://a.example/one")
        hover.clear()
        XCTAssertNil(hover.shown)
    }
}
