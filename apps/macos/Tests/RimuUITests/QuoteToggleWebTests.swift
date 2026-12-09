import AppKit
import RimuCore
import WebKit
import XCTest

@testable import RimuUI

/// Folded quotes on a real message web view: the three-dot button opens and
/// closes a quote with page scripts off, and the view takes its new height
/// without being collapsed and measured again.
///
/// The documents are the core's real head (its stylesheet and
/// Content-Security-Policy, from a core in a temporary data directory, never
/// the user's) around a test body, loaded through the message web view's own
/// coordinator, as in `BodyFitWebTests`.
@MainActor
final class QuoteToggleWebTests: XCTestCase {
    /// A message web view in a window of its own, with its coordinator.
    @MainActor
    private final class Stage {
        /// Keeps the web view in a window.
        let window: NSWindow
        /// The web view.
        let webView: MessageWebView.FittingWebView
        /// Loads documents the way the app does.
        let coordinator: MessageWebView.Coordinator
        /// The web view's width.
        let width: CGFloat = 600
        /// The heights reported so far (collapses left out).
        var heights: [CGFloat] = []
        /// How often the view was collapsed for measuring.
        var collapses: Int = 0
        /// Fulfilled by the next reported height.
        var measured: XCTestExpectation?

        /// Make a stage with an empty web view and the quote toggle script.
        init() {
            let frame: CGRect = CGRect(x: 0, y: 0, width: width, height: 300)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let schemeHandler: CIDSchemeHandler = CIDSchemeHandler { _, _ in nil }
            let configuration: WKWebViewConfiguration = MessageWebViewConfiguration.make(schemeHandler: schemeHandler)
            let handler: QuoteToggleMessageHandler = QuoteToggleMessageHandler()
            QuoteToggleScript.install(into: configuration, handler: handler)
            webView = MessageWebView.FittingWebView(frame: frame, configuration: configuration)
            window.contentView = webView
            coordinator = MessageWebView.Coordinator(
                schemeHandler: schemeHandler, navigationGuard: NavigationGuard(openExternally: { _ in }),
                imageMenu: ImageMenuController())
            webView.navigationDelegate = coordinator.navigationGuard
            coordinator.attach(webView)
            coordinator.quoteToggle = handler
            coordinator.onContentHeight = { [weak self] height in
                guard let self else {
                    return
                }
                if height <= BodyLayout.collapsedHeight {
                    self.collapses += 1
                    self.webView.setFrameSize(NSSize(width: self.width, height: MessageWebView.Coordinator.collapsedHeight))
                } else {
                    self.webView.setFrameSize(NSSize(width: self.width, height: height))
                    self.heights.append(height)
                    self.measured?.fulfill()
                    self.measured = nil
                }
            }
        }
    }

    /// The core's document head: its Content-Security-Policy and base stylesheet.
    ///
    /// - Returns: The document up to and including `</head>`.
    private func head() throws -> String {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-quote-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let preview: String = service.previewMarkdown(markdown: "x")
        let end: Range<String.Index> = try XCTUnwrap(preview.range(of: "</head>"))
        return String(preview[..<end.upperBound])
    }

    /// A reply with one folded quote that holds a second one.
    ///
    /// - Returns: The document, as the core writes it.
    private func document() throws -> String {
        let dots: String = "<span></span><span></span><span></span></summary>"
        let open: (Int) -> String = { level in
            "\(QuoteFolding.openPrefix)\(level)\(QuoteFolding.closedSuffix)\(dots)"
        }
        let body: String =
            "<p>Thursday works.</p>\(open(1))<p id=\"one\">From: Ingrid<br>Sent: Tuesday<br>Subject: Visit</p>"
            + "<p style=\"height:200px\">Could we move it?</p>\(open(2))<p id=\"two\" style=\"height:300px\">Wednesday is free.</p>"
            + "</details></details>"
        return try head() + "\n<body>\n\(body)\n</body>\n</html>\n"
    }

    /// Load a document on a stage and wait for its measured height.
    ///
    /// - Parameters:
    ///   - document: The document.
    ///   - stage: The stage.
    private func load(_ document: String, on stage: Stage) async throws {
        let measured: XCTestExpectation = expectation(description: "measured")
        stage.measured = measured
        stage.coordinator.load(document: document, messageID: 1, into: stage.webView)
        await fulfillment(of: [measured], timeout: 15)
    }

    /// Press a quote's button, as a click or the Return key on it does, and
    /// wait for the height the view takes.
    ///
    /// - Parameters:
    ///   - level: The quote's level.
    ///   - stage: The stage.
    private func press(level: Int, on stage: Stage) async throws {
        let reported: XCTestExpectation = expectation(description: "height after the toggle")
        stage.measured = reported
        _ = try await stage.webView.evaluateJavaScript(
            "document.querySelector('details[data-rimu-level=\"\(level)\"] > summary').click(); 0",
            in: nil, contentWorld: .page)
        await fulfillment(of: [reported], timeout: 15)
    }

    /// Evaluate an expression in the page's own world.
    ///
    /// - Parameters:
    ///   - expression: A JavaScript expression.
    ///   - stage: The stage.
    /// - Returns: Its value.
    private func value<T>(_ expression: String, on stage: Stage) async throws -> T {
        let result: Any? = try await stage.webView.evaluateJavaScript(expression, in: nil, contentWorld: .page)
        return try XCTUnwrap(result as? T, expression)
    }

    /// A quote opens and closes from its button, level by level; the view
    /// grows and shrinks by the quote's height without a measuring collapse,
    /// the tooltip follows, and page scripts stay off.
    func testButtonOpensAndClosesAQuote() async throws {
        let stage: Stage = Stage()
        try await load(try document(), on: stage)
        XCTAssertFalse(stage.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        let folded: CGFloat = try XCTUnwrap(stage.heights.last)
        let collapses: Int = stage.collapses
        XCTAssertLessThan(folded, 150, "only the reply and the button show")
        let closed: Double = try await value("document.querySelector('details').getBoundingClientRect().height", on: stage)
        XCTAssertLessThan(closed, 40, "a folded quote is as tall as its button")

        try await press(level: 1, on: stage)
        let one: CGFloat = try XCTUnwrap(stage.heights.last)
        XCTAssertGreaterThan(one, folded + 200, "the first quoted message shows")
        XCTAssertLessThan(one, folded + 400, "the second stays folded")
        let title: String = try await value("document.querySelector('summary').title", on: stage)
        XCTAssertEqual(title, "Hide Quoted Text")

        try await press(level: 2, on: stage)
        let two: CGFloat = try XCTUnwrap(stage.heights.last)
        XCTAssertGreaterThan(two, one + 300)
        let content: Double = try await value("document.documentElement.getBoundingClientRect().height", on: stage)
        XCTAssertEqual(Double(two), content, accuracy: 1.5, "the view is as tall as the page")

        try await press(level: 1, on: stage)
        XCTAssertEqual(try XCTUnwrap(stage.heights.last), folded, accuracy: 1.5, "closed again")
        let closedTitle: String = try await value("document.querySelector('summary').title", on: stage)
        XCTAssertEqual(closedTitle, "Show Quoted Text")
        XCTAssertEqual(stage.collapses, collapses, "no collapse for measuring")

        let seen: String = try await value(
            "typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(QuoteToggleScript.handlerName))",
            on: stage)
        XCTAssertEqual(seen, "undefined", "the page world cannot reach the handler")
    }

    /// The button is the designed pill: 30 by 16 with three dots, and the
    /// list marker is gone.
    func testButtonIsThePill() async throws {
        let stage: Stage = Stage()
        try await load(try document(), on: stage)
        let size: String = try await value(
            "(() => { const r = document.querySelector('summary').getBoundingClientRect(); return r.width + 'x' + r.height; })()",
            on: stage)
        XCTAssertEqual(size, "30x16")
        let dots: String = try await value(
            "Array.from(document.querySelectorAll('details[data-rimu-level=\"1\"] > summary > span')).map((s) => { const r = s.getBoundingClientRect(); return r.width + 'x' + r.height; }).join(' ')",
            on: stage)
        XCTAssertEqual(dots, "3x3 3x3 3x3")
        let radius: String = try await value("getComputedStyle(document.querySelector('summary')).borderRadius", on: stage)
        XCTAssertEqual(radius, "4px")
    }
}
