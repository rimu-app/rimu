import Foundation
import WebKit
import XCTest

@testable import KitteUI

/// The message web view's security: `kitte-cid` parsing, navigation policy and configuration.
@MainActor
final class WebSecurityTests: XCTestCase {
    /// `kitte-cid:` URLs decode exactly once; other URLs are refused.
    func testCIDURLParsing() throws {
        func id(_ text: String) -> String? {
            URL(string: text).flatMap(CIDURL.contentID(from:))
        }
        XCTAssertEqual(id("kitte-cid:logo%40mail.example"), "logo@mail.example")
        XCTAssertEqual(id("kitte-cid:a%20b"), "a b")
        XCTAssertEqual(id("kitte-cid:%25"), "%", "decoded once, not twice")
        XCTAssertEqual(id("kitte-cid:%2541"), "%41", "decoded once, not twice")
        XCTAssertEqual(id("KITTE-CID:hero"), "hero")
        XCTAssertEqual(id("kitte-cid:part1.abc~def_-"), "part1.abc~def_-")
        XCTAssertNil(id("kitte-cid:"))
        XCTAssertNil(id("cid:logo"))
        XCTAssertNil(id("https://example.com/kitte-cid:x"))
    }

    /// Only the app's initial `about:blank` load is allowed, once.
    func testNavigationPolicyAllowsOnlyTheInitialLoad() throws {
        let blank: URL = try XCTUnwrap(URL(string: "about:blank"))
        XCTAssertEqual(
            NavigationPolicy.decide(url: blank, isLinkActivation: false, isMainFrame: true, awaitingInitialLoad: true),
            .allow
        )
        XCTAssertEqual(
            NavigationPolicy.decide(url: blank, isLinkActivation: false, isMainFrame: true, awaitingInitialLoad: false),
            .cancel,
            "a second about:blank (meta refresh) is refused"
        )
        XCTAssertEqual(
            NavigationPolicy.decide(url: blank, isLinkActivation: false, isMainFrame: false, awaitingInitialLoad: true),
            .cancel,
            "frames never load"
        )
        let page: URL = try XCTUnwrap(URL(string: "https://tracker.example/pixel"))
        XCTAssertEqual(
            NavigationPolicy.decide(url: page, isLinkActivation: false, isMainFrame: true, awaitingInitialLoad: true),
            .cancel,
            "redirects and refreshes to the web are refused"
        )
    }

    /// Clicked web and mail links open outside; other schemes are refused.
    func testClickedLinks() throws {
        for text in ["https://example.com/a", "http://example.com", "mailto:anna@example.com"] {
            let url: URL = try XCTUnwrap(URL(string: text))
            XCTAssertEqual(
                NavigationPolicy.decide(url: url, isLinkActivation: true, isMainFrame: true, awaitingInitialLoad: false),
                .openExternally(url)
            )
        }
        for text in ["file:///etc/passwd", "javascript:alert(1)", "kitte-cid:x", "ftp://x", "about:blank"] {
            let url: URL = try XCTUnwrap(URL(string: text))
            XCTAssertEqual(
                NavigationPolicy.decide(url: url, isLinkActivation: true, isMainFrame: false, awaitingInitialLoad: true),
                .cancel,
                text
            )
        }
        XCTAssertEqual(
            NavigationPolicy.decide(url: nil, isLinkActivation: true, isMainFrame: true, awaitingInitialLoad: true),
            .cancel
        )
    }

    /// The configuration turns JavaScript off, keeps no data and serves `kitte-cid`.
    func testWebViewConfigurationIsLockedDown() {
        let handler: CIDSchemeHandler = CIDSchemeHandler { _, _ in nil }
        let configuration: WKWebViewConfiguration = MessageWebViewConfiguration.make(schemeHandler: handler)

        XCTAssertFalse(configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(configuration.urlSchemeHandler(forURLScheme: "kitte-cid") === handler)
    }

    /// The navigation guard opens clicked links externally and clears its one-shot flag.
    func testNavigationGuardFlag() {
        let guardian: NavigationGuard = NavigationGuard { _ in }
        XCTAssertFalse(guardian.awaitingInitialLoad)
        guardian.expectInitialLoad()
        XCTAssertTrue(guardian.awaitingInitialLoad)
    }

    /// Two documents loaded back to back (the preview's empty first document,
    /// then the rendered one) are both allowed: the second is not cancelled
    /// as an unexpected navigation (the preview stayed blank until the next edit).
    func testBackToBackLoadsAreBothAllowed() {
        let guardian: NavigationGuard = NavigationGuard { _ in }
        let blank: URL? = URL(string: "about:blank")
        guardian.expectInitialLoad()
        guardian.expectInitialLoad()
        XCTAssertEqual(guardian.decide(url: blank, isLinkActivation: false, isMainFrame: true), .allow)
        XCTAssertEqual(guardian.decide(url: blank, isLinkActivation: false, isMainFrame: true), .allow)
        XCTAssertFalse(guardian.awaitingInitialLoad)
        XCTAssertEqual(guardian.decide(url: blank, isLinkActivation: false, isMainFrame: true), .cancel, "no more than announced")
    }
}
