import AppKit
import WebKit
import XCTest

@testable import ShideUI

/// Un-styled mail in dark mode: the core's document is transparent and follows
/// the appearance, and the web view paints no background of its own.
///
/// Uses a real core in a temporary data directory (never the user's) only to
/// get the real stylesheet. The test reads computed styles with
/// `evaluateJavaScript`, which is app-injected script; page scripts stay off.
@MainActor
final class DarkModeWebTests: XCTestCase {
    /// Waits for a load.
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

    /// Text is light and the page transparent in dark mode; the web view draws no background.
    func testUnstyledMailIsReadableInDarkMode() async throws {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("shide-dark-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: ShideMailService = try ShideMailService.open(dataDirectory: directory, semantic: false)
        let document: String = service.previewMarkdown(markdown: "Plain text without colours.")

        let webView: WKWebView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 200),
            configuration: MessageWebViewConfiguration.make(schemeHandler: CIDSchemeHandler { _, _ in nil })
        )
        webView.appearance = NSAppearance(named: .darkAqua)
        MessageWebView.makeTransparent(webView)
        XCTAssertEqual(webView.value(forKey: "drawsBackground") as? Bool, false)

        let finished: XCTestExpectation = expectation(description: "loaded")
        let waiter: Waiter = Waiter(finished: finished)
        webView.navigationDelegate = waiter
        webView.loadHTMLString(document, baseURL: nil)
        await fulfillment(of: [finished], timeout: 10)

        let colorValue: Any? = try await webView.evaluateJavaScript("getComputedStyle(document.body).color")
        let backgroundValue: Any? = try await webView.evaluateJavaScript("getComputedStyle(document.body).backgroundColor")
        let color: String = try XCTUnwrap(colorValue as? String)
        let background: String = try XCTUnwrap(backgroundValue as? String)
        let channels: [Double] = color.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
        XCTAssertGreaterThanOrEqual(channels.count, 3, color)
        let brightness: Double = channels.prefix(3).reduce(0, +) / (3 * 255)
        XCTAssertGreaterThan(brightness, 0.6, "un-styled text is light in dark mode: \(color)")
        XCTAssertTrue(background == "rgba(0, 0, 0, 0)" || background == "transparent", background)
    }
    /// A body on the paper card renders light (dark text) even when the window is dark.
    func testLightSchemeWebViewRendersLightInDarkWindow() async throws {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("shide-paper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: ShideMailService = try ShideMailService.open(dataDirectory: directory, semantic: false)
        let document: String = service.previewMarkdown(markdown: "Plain text without colours.")
        XCTAssertNil(MessageWebView.schemeAppearance(lightScheme: false), "off paper the view follows the window")

        let window: NSWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let webView: WKWebView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 200),
            configuration: MessageWebViewConfiguration.make(schemeHandler: CIDSchemeHandler { _, _ in nil })
        )
        window.contentView = webView
        webView.appearance = MessageWebView.schemeAppearance(lightScheme: true)
        MessageWebView.makeTransparent(webView)

        let finished: XCTestExpectation = expectation(description: "loaded")
        let waiter: Waiter = Waiter(finished: finished)
        webView.navigationDelegate = waiter
        webView.loadHTMLString(document, baseURL: nil)
        await fulfillment(of: [finished], timeout: 10)

        let colorValue: Any? = try await webView.evaluateJavaScript("getComputedStyle(document.body).color")
        let color: String = try XCTUnwrap(colorValue as? String)
        let channels: [Double] = color.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
        XCTAssertGreaterThanOrEqual(channels.count, 3, color)
        let brightness: Double = channels.prefix(3).reduce(0, +) / (3 * 255)
        XCTAssertLessThan(brightness, 0.4, "text is dark on paper: \(color)")
        window.close()
    }
}
