import Foundation
import WebKit
import XCTest

@testable import KitteUI

/// The link hover script in a real `WKWebView` with the app's locked-down
/// configuration: it reports links while page scripts stay off, and the page
/// cannot reach its handler.
@MainActor
final class LinkHoverWebTests: XCTestCase {
    /// Fulfils an expectation when the document finished loading.
    private final class LoadWaiter: NSObject, WKNavigationDelegate {
        /// The guard that decides navigations.
        let navigationGuard: NavigationGuard
        /// Fulfilled when the load finishes.
        let finished: XCTestExpectation

        /// Create a waiter.
        ///
        /// - Parameters:
        ///   - navigationGuard: The guard to forward decisions to.
        ///   - finished: The expectation to fulfil.
        init(navigationGuard: NavigationGuard, finished: XCTestExpectation) {
            self.navigationGuard = navigationGuard
            self.finished = finished
        }

        /// Forward the decision to the guard.
        ///
        /// - Parameters:
        ///   - webView: The web view.
        ///   - navigationAction: The navigation.
        ///   - decisionHandler: Receives the decision.
        func webView(
            _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            navigationGuard.webView(webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler)
        }

        /// Fulfil the expectation.
        ///
        /// - Parameters:
        ///   - webView: The web view.
        ///   - navigation: The navigation.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished.fulfill()
        }
    }

    /// Reports arrive for pointer and focus events on links (also on a child
    /// of the link), an empty report hides, page scripts do not run, the page
    /// world sees no handler, and the configuration keeps JavaScript off.
    func testReportsLinksWithPageScriptsOff() async throws {
        let reports: LockedBox<[String?]> = LockedBox([])
        let configuration: WKWebViewConfiguration = MessageWebViewConfiguration.make(
            schemeHandler: CIDSchemeHandler { _, _ in nil })
        let handler: LinkHoverMessageHandler = LinkHoverMessageHandler { href in reports.update { $0.append(href) } }
        LinkHoverScript.install(into: configuration, handler: handler)
        XCTAssertFalse(configuration.defaultWebpagePreferences.allowsContentJavaScript, "page JavaScript stays off")

        let navigationGuard: NavigationGuard = NavigationGuard { _ in XCTFail("nothing should open") }
        let finished: XCTestExpectation = expectation(description: "loaded")
        let waiter: LoadWaiter = LoadWaiter(navigationGuard: navigationGuard, finished: finished)
        let webView: WKWebView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        webView.navigationDelegate = waiter
        let document: String = """
            <html><head><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'">
            <title>original</title></head><body>
            <script>document.title = "script ran";</script>
            <a id="shop" href="https://shop.example/p?utm_source=x"><span id="inner">Shop</span></a>
            <p id="text">Plain text</p>
            </body></html>
            """
        navigationGuard.expectInitialLoad()
        webView.loadHTMLString(document, baseURL: nil)
        await fulfillment(of: [finished], timeout: 10)

        // Events dispatched in the page's own world reach the isolated script's listeners.
        let dispatch: (String, String) async throws -> Void = { id, type in
            let eventClass: String = type.hasPrefix("focus") ? "FocusEvent" : "MouseEvent"
            _ = try await webView.evaluateJavaScript(
                "document.getElementById('\(id)').dispatchEvent(new \(eventClass)('\(type)', {bubbles: true})); 0",
                in: nil, contentWorld: .page)
        }
        try await dispatch("inner", "mouseover")
        try await dispatch("text", "mouseover")
        try await dispatch("shop", "focusin")
        try await dispatch("shop", "focusout")
        let deadline: Date = Date().addingTimeInterval(5)
        while reports.value.count < 4 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(
            reports.value,
            ["https://shop.example/p?utm_source=x", nil, "https://shop.example/p?utm_source=x", nil])

        let title: String? = try await webView.evaluateJavaScript("document.title") as? String
        XCTAssertEqual(title, "original", "page scripts must not run")
        let seen: String? = try await webView.evaluateJavaScript(
            "typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(LinkHoverScript.handlerName))",
            in: nil, contentWorld: .page) as? String
        XCTAssertEqual(seen, "undefined", "the page world cannot reach the handler")
        LinkHoverScript.uninstall(from: configuration.userContentController)
    }

    /// Only a bounded, non-empty string counts as an address.
    func testHrefValidation() {
        XCTAssertEqual(LinkHoverScript.href(from: "https://a.example/"), "https://a.example/")
        XCTAssertNil(LinkHoverScript.href(from: ""))
        XCTAssertNil(LinkHoverScript.href(from: 42))
        XCTAssertNil(LinkHoverScript.href(from: ["https://a.example/"]))
        XCTAssertNil(LinkHoverScript.href(from: String(repeating: "a", count: LinkHoverScript.maxLength + 1)))
    }
}
