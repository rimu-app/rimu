import Foundation
import ShideCore
import WebKit
import XCTest

@testable import ShideUI

/// Loads hostile documents into a real `WKWebView` with the app's configuration.
@MainActor
final class WebViewIntegrationTests: XCTestCase {
    /// Records navigation completion for the test.
    private final class LoadWaiter: NSObject, WKNavigationDelegate {
        /// The guard under test, which decides navigations.
        let navigationGuard: NavigationGuard
        /// Fulfilled when the first load finishes.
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
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            navigationGuard.webView(webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler)
        }

        /// Fulfil the expectation when the document finished loading.
        ///
        /// - Parameters:
        ///   - webView: The web view.
        ///   - navigation: The navigation.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished.fulfill()
        }
    }

    /// Scripts do not run, `shide-cid` images are requested with the decoded id
    /// for the current message, and a meta refresh does not navigate away.
    func testHostileDocumentStaysInert() async throws {
        let requested: LockedBox<[String]> = LockedBox([])
        let png: Data = try XCTUnwrap(
            Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")
        )
        let handler: CIDSchemeHandler = CIDSchemeHandler { messageID, contentID in
            requested.update { $0.append("\(messageID.map(String.init) ?? "nil")|\(contentID)") }
            return InlineImage(mime: "image/png", data: png)
        }
        handler.messageID = 7
        let navigationGuard: NavigationGuard = NavigationGuard { _ in XCTFail("nothing should open externally") }
        let finished: XCTestExpectation = expectation(description: "document loaded")
        let waiter: LoadWaiter = LoadWaiter(navigationGuard: navigationGuard, finished: finished)
        let webView: WKWebView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 300),
            configuration: MessageWebViewConfiguration.make(schemeHandler: handler)
        )
        webView.navigationDelegate = waiter

        let document: String = """
            <html><head><title>original</title>
            <meta http-equiv="refresh" content="0;url=https://example.com/">
            </head><body>
            <script>document.title = "script ran";</script>
            <img id="logo" src="shide-cid:logo%40mail.example">
            </body></html>
            """
        navigationGuard.expectInitialLoad()
        webView.loadHTMLString(document, baseURL: nil)
        await fulfillment(of: [finished], timeout: 10)

        let deadline: Date = Date().addingTimeInterval(5)
        var imageWidth: Int = 0
        while Date() < deadline {
            imageWidth = (try? await webView.evaluateJavaScript("document.getElementById('logo').naturalWidth") as? Int) ?? 0
            if imageWidth == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let title: String? = try await webView.evaluateJavaScript("document.title") as? String

        XCTAssertEqual(title, "original", "page scripts must not run")
        XCTAssertEqual(requested.value, ["7|logo@mail.example"])
        XCTAssertEqual(imageWidth, 1, "the inline image was served")
        XCTAssertEqual(webView.url?.absoluteString, "about:blank", "the meta refresh was cancelled")
        XCTAssertFalse(navigationGuard.awaitingInitialLoad)
    }
}
