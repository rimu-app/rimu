import AppKit
import RimuCore
import WebKit
import XCTest

@testable import RimuUI

/// Shrink-to-fit on a real message web view: mail laid out wider than the
/// view is zoomed out before its height is measured, never below 0.6, and
/// the height reported is the height at that zoom.
///
/// The documents are the core's real head (its stylesheet and
/// Content-Security-Policy, from a core in a temporary data directory, never
/// the user's) around a test body, loaded through the message web view's own
/// coordinator, as in `DarkenWebTests`. Two bodies are the renderer's
/// fixtures (`crates/rimu-render/tests/fixtures`).
@MainActor
final class BodyFitWebTests: XCTestCase {
    /// Records the scroll events a fitted web view hands to its parent.
    private final class ScrollCatcher: NSView {
        /// How many scroll events arrived.
        var scrolls: Int = 0

        /// Count a scroll event.
        ///
        /// - Parameter event: The event.
        override func scrollWheel(with event: NSEvent) {
            scrolls += 1
        }
    }

    /// A message web view in a window of its own, with its coordinator.
    @MainActor
    private final class Stage {
        /// Keeps the web view in a window.
        let window: NSWindow
        /// The web view's parent, which gets the scroll events it passes on.
        let container: ScrollCatcher
        /// The web view.
        let webView: MessageWebView.FittingWebView
        /// Loads documents the way the app does.
        let coordinator: MessageWebView.Coordinator
        /// The width the web view is kept at, as the reading pane would.
        var width: CGFloat
        /// The heights measured so far (collapses left out).
        var heights: [CGFloat] = []
        /// Fulfilled by the next measured height.
        var measured: XCTestExpectation?

        /// Make a stage with an empty web view.
        ///
        /// - Parameters:
        ///   - width: The web view's width.
        ///   - appearance: The window's appearance.
        init(width: CGFloat, appearance: NSAppearance.Name) {
            self.width = width
            let frame: CGRect = CGRect(x: 0, y: 0, width: width, height: 300)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let schemeHandler: CIDSchemeHandler = CIDSchemeHandler { _, _ in nil }
            webView = MessageWebView.FittingWebView(
                frame: frame, configuration: MessageWebViewConfiguration.make(schemeHandler: schemeHandler))
            container = ScrollCatcher(frame: frame)
            container.addSubview(webView)
            window.contentView = container
            coordinator = MessageWebView.Coordinator(
                schemeHandler: schemeHandler, navigationGuard: NavigationGuard(openExternally: { _ in }),
                imageMenu: ImageMenuController())
            webView.navigationDelegate = coordinator.navigationGuard
            webView.passesScrollToParent = true
            coordinator.attach(webView)
            coordinator.imageLifter = ImageLifter(fetch: { _ in nil })
            coordinator.onContentHeight = { [weak self] height in
                guard let self else {
                    return
                }
                if height <= BodyLayout.collapsedHeight {
                    // What the layout does while the body is measured.
                    self.webView.setFrameSize(NSSize(width: self.width, height: MessageWebView.Coordinator.collapsedHeight))
                } else {
                    // And once it is: the web view takes its height.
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
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-fit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let preview: String = service.previewMarkdown(markdown: "x")
        let end: Range<String.Index> = try XCTUnwrap(preview.range(of: "</head>"))
        XCTAssertTrue(preview.contains("Content-Security-Policy"), "the core's head carries the policy")
        return String(preview[..<end.upperBound])
    }

    /// Wrap a body in the core's document.
    ///
    /// - Parameters:
    ///   - body: The body's HTML.
    ///   - bodyTag: The opening body tag.
    /// - Returns: The document, as the core writes one for HTML mail.
    private func document(body: String, bodyTag: String = "<body>") throws -> String {
        try head() + "\n\(bodyTag)\n\(body)\n</body>\n</html>\n"
    }

    /// One of the renderer's fixture mails in the core's document: the
    /// mail's style block and the content of its body, in a body without margins
    /// as the mail asks for.
    ///
    /// - Parameter name: The fixture's file name without `.html`.
    /// - Returns: The document.
    private func fixture(_ name: String) throws -> String {
        let file: URL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("crates/rimu-render/tests/fixtures/\(name).html")
        let mail: String = try String(contentsOf: file, encoding: .utf8)
        let style: Range<String.Index> = try XCTUnwrap(mail.range(of: "<style>"))
        let styleEnd: Range<String.Index> = try XCTUnwrap(mail.range(of: "</style>"))
        let bodyTag: Range<String.Index> = try XCTUnwrap(mail.range(of: "<body[^>]*>", options: .regularExpression))
        let bodyEnd: Range<String.Index> = try XCTUnwrap(mail.range(of: "</body>"))
        let content: String = String(mail[style.lowerBound..<styleEnd.upperBound]) + String(mail[bodyTag.upperBound..<bodyEnd.lowerBound])
        return try document(body: content, bodyTag: "<body style=\"margin:0\">")
    }

    /// Show a document the way the reading pane does and wait until its
    /// height has been measured (the moment the app reveals the body).
    ///
    /// - Parameters:
    ///   - document: The document.
    ///   - width: The web view's width.
    ///   - appearance: The window's appearance.
    ///   - darkenedPane: The pane colour to darken onto; `nil` shows the document as it is.
    /// - Returns: The stage, with the document loaded, fitted and measured.
    private func show(
        _ document: String, width: CGFloat, appearance: NSAppearance.Name = .aqua, darkenedPane: ThemeColor? = nil
    ) async throws -> Stage {
        let stage: Stage = Stage(width: width, appearance: appearance)
        try await load(document, darkenedPane: darkenedPane, on: stage)
        return stage
    }

    /// Load a document on a stage and wait for its measured height.
    ///
    /// - Parameters:
    ///   - document: The document.
    ///   - darkenedPane: The pane colour to darken onto; `nil` shows the document as it is.
    ///   - stage: The stage.
    private func load(_ document: String, darkenedPane: ThemeColor? = nil, on stage: Stage) async throws {
        let measured: XCTestExpectation = expectation(description: "measured")
        stage.measured = measured
        stage.coordinator.load(document: document, messageID: 1, darkenedPane: darkenedPane, into: stage.webView)
        await fulfillment(of: [measured], timeout: 15)
    }

    /// Give the web view another width, as a resized reading pane does, and
    /// wait for the height measured at it.
    ///
    /// - Parameters:
    ///   - width: The new width.
    ///   - stage: The stage.
    private func resize(to width: CGFloat, on stage: Stage) async throws {
        let measured: XCTestExpectation = expectation(description: "measured again")
        stage.measured = measured
        stage.width = width
        stage.webView.setFrameSize(NSSize(width: width, height: stage.webView.frame.height))
        await fulfillment(of: [measured], timeout: 15)
    }

    /// Evaluate an expression in the page's own world and return its number.
    ///
    /// - Parameters:
    ///   - expression: A JavaScript expression that yields a number.
    ///   - webView: The web view.
    /// - Returns: The number.
    private func number(_ expression: String, in webView: WKWebView) async throws -> Double {
        let value: Any? = try await webView.evaluateJavaScript(expression)
        return try XCTUnwrap(value as? Double, expression)
    }

    /// A plain mouse-wheel event.
    ///
    /// - Parameters:
    ///   - deltaX: Pixels sideways.
    ///   - deltaY: Pixels up or down.
    /// - Returns: The event.
    private func wheel(deltaX: Int32, deltaY: Int32) throws -> NSEvent {
        let event: CGEvent = try XCTUnwrap(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0))
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    /// Mail that fits the view keeps page zoom 1 and its natural height.
    func testMailThatFitsIsNotScaled() async throws {
        let stage: Stage = try await show(
            try document(body: "<div id='box' style='height:300px'>text</div>", bodyTag: "<body style='margin:0'>"), width: 600)
        defer { stage.window.close() }
        XCTAssertEqual(stage.webView.pageZoom, 1)
        XCTAssertFalse(stage.webView.scrollsSideways)
        XCTAssertEqual(try XCTUnwrap(stage.heights.last), 300, accuracy: 2)
    }

    /// A table wider than the view is zoomed out by the ratio of the widths,
    /// fits afterwards, and the height reported is the zoomed height.
    func testWiderMailIsZoomedOutAndItsHeightIsTheZoomedHeight() async throws {
        let body: String = "<table width='800' cellpadding='0' cellspacing='0' style='width:800px'><tr><td style='height:400px'>x</td></tr></table>"
        let stage: Stage = try await show(try document(body: body, bodyTag: "<body style='margin:0'>"), width: 600)
        defer { stage.window.close() }
        XCTAssertEqual(stage.webView.pageZoom, 0.75, accuracy: 0.005)
        XCTAssertFalse(stage.webView.scrollsSideways)
        XCTAssertEqual(try XCTUnwrap(stage.heights.last), 300, accuracy: 3, "400 px at 0.75")
        XCTAssertEqual(stage.heights.count, 1, "only the final height is reported")
        let overflow: Double = try await number(
            "document.documentElement.scrollWidth - document.documentElement.clientWidth", in: stage.webView)
        XCTAssertLessThanOrEqual(overflow, 1, "nothing is cut off at the side")
    }

    /// The 1100 px statement is zoomed to fit an 800 pt pane, and stops at
    /// 0.6 with sideways scrolling in a 500 pt one.
    func testWideTableFixture() async throws {
        let wide: String = try fixture("wide_table")
        let roomy: Stage = try await show(wide, width: 800)
        defer { roomy.window.close() }
        XCTAssertEqual(roomy.webView.pageZoom, 800.0 / 1100.0, accuracy: 0.01)
        XCTAssertFalse(roomy.webView.scrollsSideways)

        let narrow: Stage = try await show(wide, width: 500)
        defer { narrow.window.close() }
        XCTAssertEqual(narrow.webView.pageZoom, BodyFit.minimumScale, accuracy: 0.0001)
        XCTAssertTrue(narrow.webView.scrollsSideways)
        // The same table, each at its own zoom; the narrow one may add the height of a sideways scroll bar.
        let natural: CGFloat = try XCTUnwrap(roomy.heights.last) / roomy.webView.pageZoom
        let narrowHeight: CGFloat = try XCTUnwrap(narrow.heights.last)
        XCTAssertGreaterThan(narrowHeight, natural * BodyFit.minimumScale - 4)
        XCTAssertLessThan(narrowHeight, natural * BodyFit.minimumScale + 20)
    }

    /// Simplified mail reads in a 640 px column at page zoom 1, also in a
    /// narrow pane: a picture drawn wider than the pane shrinks, a long
    /// preformatted line wraps and a table of figures keeps whole words.
    /// Only a table too wide for the pane is zoomed out, like any wide mail.
    func testSimplifiedMailFitsWithoutZoom() async throws {
        let row: String = "<tr><td>Ethiopia Guji, 340 g</td><td>2</td><td>$36.00</td></tr>"
        let body: String =
            "<h1>Receipt</h1><p><img id=\"wide\" width=\"1100\" height=\"200\" src=\"data:image/gif;base64,R0lGODlhAQABAAAAACw=\"></p>"
            + "<table id=\"figures\"><tr><th>Item</th><th>Qty</th><th>Price</th></tr>\(row)\(row)</table>"
            + "<pre>\(String(repeating: "x", count: 400))</pre>"
        let simplified: String = try document(body: body, bodyTag: "<body class=\"rimu-text rimu-simple\">")
        for width: CGFloat in [360, 900] {
            let stage: Stage = try await show(simplified, width: width)
            defer { stage.window.close() }
            XCTAssertEqual(stage.webView.pageZoom, 1, "\(width)")
            XCTAssertFalse(stage.webView.scrollsSideways, "\(width)")
            let overflow: Double = try await number(
                "document.documentElement.scrollWidth - document.documentElement.clientWidth", in: stage.webView)
            XCTAssertLessThanOrEqual(overflow, 1, "\(width)")
            let column: Double = try await number("document.body.getBoundingClientRect().width", in: stage.webView)
            // Up to 17 pt less where the Mac always shows scroll bars, as with a mouse: the mail was measured beside one.
            XCTAssertLessThanOrEqual(column, min(640, Double(width)) + 1, "\(width)")
            XCTAssertGreaterThanOrEqual(column, min(640, Double(width) - 17) - 1, "\(width)")
            let cell: Double = try await number("document.querySelector('#figures th').getBoundingClientRect().height", in: stage.webView)
            XCTAssertLessThan(cell, 32, "a word is never broken, \(width)")
        }

        let wide: String = "<tr>" + String(repeating: "<td>Commission 1,234.00</td>", count: 8) + "</tr>"
        let statement: String = try document(
            body: "<table id=\"figures\">\(wide)\(wide)</table>", bodyTag: "<body class=\"rimu-text rimu-simple\">")
        let stage: Stage = try await show(statement, width: 700)
        defer { stage.window.close() }
        XCTAssertLessThan(stage.webView.pageZoom, 1, "a table wider than the pane is zoomed out, not broken inside words")
        let cell: Double = try await number("document.querySelector('#figures td').getBoundingClientRect().height", in: stage.webView)
        XCTAssertLessThan(cell, 54, "two lines of whole words at most")
    }

    /// A long preformatted line (a quoted diff) wraps, so the text around it
    /// keeps its size and nothing is cut off, also inside a layout table.
    func testLongPreformattedLineWrapsWithoutZoom() async throws {
        let row: String = "&gt; +| `water-plants` | " + String(repeating: "Waters every plant on the balcony. ", count: 12) + "|"
        let quoted: String = "<p>In <a href=\"https://example.com\">docs/garden.md</a>:</p><pre style=\"color:#555\">\(row)\n&gt; +| `rest` | Waits. |</pre><p>Looks good.</p>"
        let layoutTable: String = "<table width=\"100%\"><tr><td>\(quoted)</td></tr></table>"
        for body: String in [quoted, layoutTable] {
            for width: CGFloat in [360, 900] {
                let stage: Stage = try await show(try document(body: body), width: width)
                defer { stage.window.close() }
                XCTAssertEqual(stage.webView.pageZoom, 1, "\(width)")
                XCTAssertFalse(stage.webView.scrollsSideways, "\(width)")
                let overflow: Double = try await number(
                    "document.documentElement.scrollWidth - document.documentElement.clientWidth", in: stage.webView)
                XCTAssertLessThanOrEqual(overflow, 1, "\(width)")
            }
        }
    }

    /// Preformatted text without a space (a token, a long path) wraps inside a
    /// layout table too, so the text around it keeps its size.
    func testLongPreformattedWordWrapsInALayoutTable() async throws {
        let token: String = String(repeating: "a1b2c3d4", count: 30)
        let link: String = "https://example.com/" + String(repeating: "reports/", count: 30)
        let spacer: String = "<td width=\"20\">&nbsp;</td>"
        for cells: String in ["<td><pre>\(token)</pre></td>", "\(spacer)<td><pre>\(link)</pre></td>"] {
            let body: String = "<p>The key:</p><table width=\"100%\"><tr>\(cells)</tr></table><p>Keep it.</p>"
            for width: CGFloat in [360, 900] {
                let stage: Stage = try await show(try document(body: body), width: width)
                defer { stage.window.close() }
                XCTAssertEqual(stage.webView.pageZoom, 1, "\(width)")
                XCTAssertFalse(stage.webView.scrollsSideways, "\(width)")
            }
        }
    }

    /// Line numbers beside code, both preformatted, stay on one line.
    func testLineNumbersBesideCodeAreNotBroken() async throws {
        let code: String = String(repeating: "one two three ", count: 30)
        let body: String = "<table><tr><td><pre id=\"number\">1234</pre></td><td><pre>\(code)</pre></td></tr></table>"
        let stage: Stage = try await show(try document(body: body), width: 600)
        defer { stage.window.close() }
        XCTAssertEqual(stage.webView.pageZoom, 1)
        let height: Double = try await number(
            "document.querySelector('td pre').getBoundingClientRect().height", in: stage.webView)
        XCTAssertLessThan(height, 30, "one line")
    }

    /// Mail that sets how its preformatted text wraps keeps its own rule.
    func testMailThatForbidsWrappingIsStillZoomedOut() async throws {
        let line: String = String(repeating: "one two three ", count: 60)
        let stage: Stage = try await show(try document(body: "<pre style=\"white-space:pre\">\(line)</pre>"), width: 600)
        defer { stage.window.close() }
        XCTAssertEqual(stage.webView.pageZoom, BodyFit.minimumScale, accuracy: 0.0001)
        XCTAssertTrue(stage.webView.scrollsSideways)
    }

    /// The ratings table keeps whole words in its header: every header cell
    /// is one line high, at page zoom 1 and zoomed out in a narrower pane.
    func testRatingsTableKeepsWholeWords() async throws {
        let ratings: String = try fixture("ratings_table")
        XCTAssertTrue(ratings.contains("margin:16px 20px;overflow-wrap:break-word}"), "the core linked into the tests has the current base style")
        for width: CGFloat in [640, 480] {
            let stage: Stage = try await show(ratings, width: width)
            defer { stage.window.close() }
            XCTAssertEqual(stage.webView.pageZoom, min(1, width / 600), accuracy: 0.01, "\(width)")
            XCTAssertFalse(stage.webView.scrollsSideways)
            let tallest: Double = try await number(
                "Math.max(...Array.from(document.querySelectorAll('.rt th')).map(e => e.getBoundingClientRect().height))",
                in: stage.webView)
            let lowest: Double = try await number(
                "Math.min(...Array.from(document.querySelectorAll('.rt th')).map(e => e.getBoundingClientRect().height))",
                in: stage.webView)
            XCTAssertEqual(tallest, lowest, accuracy: 0.5, "every header cell has the same single line")
            XCTAssertLessThan(tallest, 40, "one line of 13 px text with 6 px padding")
        }
    }

    /// Mail whose width follows the viewport cannot be made to fit: it is
    /// zoomed out once and then scrolls sideways.
    func testMailThatFollowsTheViewportScrollsSideways() async throws {
        let stage: Stage = try await show(
            try document(body: "<div style='width:150%;height:100px'>x</div>", bodyTag: "<body style='margin:0'>"), width: 600)
        defer { stage.window.close() }
        // 0.686 where the Mac always shows scroll bars, as with a mouse: one takes 17 pt while the mail is measured.
        XCTAssertEqual(stage.webView.pageZoom, 1 / 1.5, accuracy: 0.02)
        XCTAssertTrue(stage.webView.scrollsSideways)
    }

    /// A wider view fits again from scratch: more room means less zoom, up
    /// to none, and the height is measured again at the new zoom.
    func testWidthChangeFitsAgain() async throws {
        let body: String = "<table width='800' cellpadding='0' cellspacing='0' style='width:800px'><tr><td style='height:400px'>x</td></tr></table>"
        let stage: Stage = try await show(try document(body: body, bodyTag: "<body style='margin:0'>"), width: 600)
        defer { stage.window.close() }
        XCTAssertEqual(stage.webView.pageZoom, 0.75, accuracy: 0.005)

        try await resize(to: 700, on: stage)
        XCTAssertEqual(stage.webView.pageZoom, 0.875, accuracy: 0.005)
        XCTAssertEqual(try XCTUnwrap(stage.heights.last), 350, accuracy: 3)

        try await resize(to: 900, on: stage)
        XCTAssertEqual(stage.webView.pageZoom, 1)
        XCTAssertEqual(try XCTUnwrap(stage.heights.last), 400, accuracy: 2)

        try await resize(to: 400, on: stage)
        XCTAssertEqual(stage.webView.pageZoom, BodyFit.minimumScale, accuracy: 0.0001)
        XCTAssertTrue(stage.webView.scrollsSideways)
        XCTAssertEqual(try XCTUnwrap(stage.heights.last), 240, accuracy: 3)
    }

    /// The next document starts unscaled: a zoom never carries over.
    func testNextDocumentStartsUnscaled() async throws {
        let wide: String = try document(
            body: "<div style='width:2000px;height:50px'>x</div>", bodyTag: "<body style='margin:0'>")
        let stage: Stage = try await show(wide, width: 600)
        defer { stage.window.close() }
        XCTAssertEqual(stage.webView.pageZoom, BodyFit.minimumScale, accuracy: 0.0001)
        XCTAssertTrue(stage.webView.scrollsSideways)

        try await load(try document(body: "<p>short</p>"), on: stage)
        XCTAssertEqual(stage.webView.pageZoom, 1)
        XCTAssertFalse(stage.webView.scrollsSideways)
    }

    /// A darkened body is fitted like any other, after it is darkened.
    func testDarkenedMailIsFitted() async throws {
        let body: String = "<table id='t' width='800' cellpadding='0' cellspacing='0' bgcolor='#ffffff' style='width:800px;color:#111111'><tr><td style='height:400px'>x</td></tr></table>"
        let pane: ThemeColor = BodyPaper.paneColor(in: BuiltInThemes.arctic.dark)
        let stage: Stage = try await show(
            try document(body: body, bodyTag: "<body style='margin:0'>"), width: 600, appearance: .darkAqua, darkenedPane: pane)
        defer { stage.window.close() }
        XCTAssertEqual(stage.webView.pageZoom, 0.75, accuracy: 0.005)
        XCTAssertEqual(try XCTUnwrap(stage.heights.last), 300, accuracy: 3)
        let value: Any? = try await stage.webView.evaluateJavaScript(
            "getComputedStyle(document.querySelector('#t')).backgroundColor")
        XCTAssertNotEqual(value as? String, "rgb(255, 255, 255)", "and it is darkened")
    }

    /// A fitted view hands every scroll to its parent, except sideways
    /// scrolls of a body that scrolls sideways.
    func testOnlySidewaysScrollsOfAnOverflowingBodyStayInThePage() async throws {
        let stage: Stage = try await show(
            try document(body: "<div style='width:2000px;height:50px'>x</div>", bodyTag: "<body style='margin:0'>"), width: 600)
        defer { stage.window.close() }
        XCTAssertTrue(stage.webView.scrollsSideways)

        stage.webView.scrollWheel(with: try wheel(deltaX: 0, deltaY: -30))
        XCTAssertEqual(stage.container.scrolls, 1, "a vertical scroll goes to the reading pane")
        stage.webView.scrollWheel(with: try wheel(deltaX: -30, deltaY: 0))
        XCTAssertEqual(stage.container.scrolls, 1, "a sideways scroll stays in the page")

        stage.webView.scrollsSideways = false
        stage.webView.scrollWheel(with: try wheel(deltaX: -30, deltaY: 0))
        XCTAssertEqual(stage.container.scrolls, 2, "a body that fits passes sideways scrolls on too")
    }
}
