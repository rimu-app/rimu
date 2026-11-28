import WebKit
import XCTest

@testable import ShideUI

/// The JavaScript-free content height measurement on a real `WKWebView`.
@MainActor
final class ContentHeightTests: XCTestCase {
    /// Waits for a load to finish.
    private final class Waiter: NSObject, WKNavigationDelegate {
        /// Fulfilled on finish.
        let finished: XCTestExpectation

        /// Create a waiter.
        ///
        /// - Parameter finished: The expectation.
        init(finished: XCTestExpectation) {
            self.finished = finished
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

    /// Load a document into a 400 pt wide web view and measure it.
    ///
    /// - Parameters:
    ///   - html: The document.
    ///   - viewHeight: The web view's height while measuring.
    /// - Returns: The measured height.
    private func measure(_ html: String, viewHeight: CGFloat = 1) async throws -> CGFloat {
        let handler: CIDSchemeHandler = CIDSchemeHandler { _, _ in nil }
        let webView: WKWebView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 400, height: viewHeight),
            configuration: MessageWebViewConfiguration.make(schemeHandler: handler)
        )
        let finished: XCTestExpectation = expectation(description: "loaded")
        let waiter: Waiter = Waiter(finished: finished)
        webView.navigationDelegate = waiter
        webView.loadHTMLString(html, baseURL: nil)
        await fulfillment(of: [finished], timeout: 10)
        let height: CGFloat? = await ContentHeight.measure(webView)
        return try XCTUnwrap(height)
    }

    /// Measured in a 1 pt high view, the result is the content height.
    func testMeasuresTheContent() async throws {
        let tall: CGFloat = try await measure("<body style='margin:0'><div style='height:1234px'></div></body>")
        XCTAssertEqual(tall, 1234, accuracy: 2)
        let short: CGFloat = try await measure("<body style='margin:0'><div style='height:40px'></div></body>")
        XCTAssertEqual(short, 40, accuracy: 2)
    }

    /// In a taller view the export never reports less than the view, which is
    /// why the message view collapses to 1 pt before re-measuring.
    func testTallerViewReportsAtLeastTheView() async throws {
        let short: CGFloat = try await measure("<body style='margin:0'><div style='height:40px'></div></body>", viewHeight: 100)
        XCTAssertEqual(short, 100, accuracy: 1)
    }
}
