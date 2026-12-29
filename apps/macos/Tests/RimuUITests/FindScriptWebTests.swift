import AppKit
import RimuCore
import WebKit
import XCTest

@testable import RimuUI

/// Finding words on a real message web view: what counts as a match, that
/// the marks move nothing, and that everything is taken back.
///
/// The documents are the core's real head around a test body, loaded
/// through the message web view's own coordinator, as in `QuoteToggleWebTests`.
@MainActor
final class FindScriptWebTests: XCTestCase {
    /// A message web view in a scroll view, as in the reading pane.
    @MainActor
    private final class Stage {
        /// Keeps the web view in a window.
        let window: NSWindow
        /// Stands for the reading pane.
        let scrollView: NSScrollView
        /// The kit whose web view is used.
        let kit: MessageWebViewKit
        /// Loads documents the way the app does.
        let coordinator: MessageWebView.Coordinator
        /// The heights reported so far (collapses left out).
        var heights: [CGFloat] = []
        /// Fulfilled by the next reported height.
        var measured: XCTestExpectation?

        /// The web view.
        var webView: MessageWebView.FittingWebView { kit.webView }

        /// Make a stage with an empty web view.
        init() {
            let frame: CGRect = CGRect(x: 0, y: 0, width: 600, height: 300)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            scrollView = NSScrollView(frame: frame)
            window.contentView = scrollView
            kit = MessageWebViewKit(navigationGuard: NavigationGuard(openExternally: { _ in }))
            coordinator = MessageWebView.Coordinator(kit: kit, pool: MessageWebViewPool())
            coordinator.quoteToggle = kit.quoteToggle
            kit.webView.setFrameSize(frame.size)
            scrollView.documentView = kit.webView
            coordinator.attach(kit.webView)
            coordinator.onContentHeight = { [weak self] height in
                guard let self else {
                    return
                }
                self.webView.setFrameSize(NSSize(width: 600, height: height))
                if height > BodyLayout.collapsedHeight {
                    self.heights.append(height)
                    self.measured?.fulfill()
                    self.measured = nil
                }
            }
        }

        /// Count the matches of some words.
        ///
        /// - Parameter query: The words.
        /// - Returns: How many there are.
        func count(_ query: String) async -> Int {
            await coordinator.markMatches(of: query)
        }
    }

    /// Load a body on a new stage and wait until it is measured.
    ///
    /// - Parameter body: The body's HTML.
    /// - Returns: The stage.
    private func stage(_ body: String) async throws -> Stage {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-find-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let preview: String = service.previewMarkdown(markdown: "x")
        let end: Range<String.Index> = try XCTUnwrap(preview.range(of: "</head>"))
        let document: String = ThemeStyle.inject(
            ThemeStyle.style(for: BuiltInThemes.arctic, onPaper: false), into: String(preview[..<end.upperBound]))
        let stage: Stage = Stage()
        let measured: XCTestExpectation = expectation(description: "measured")
        stage.measured = measured
        stage.coordinator.load(document: "\(document)\n<body>\n\(body)\n</body>\n</html>\n", messageID: 1, into: stage.webView)
        await fulfillment(of: [measured], timeout: 15)
        return stage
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

    /// Case, accents, spaces and line breaks do not matter; elements inside
    /// a paragraph do not part a word, paragraphs do.
    func testWhatIsAMatch() async throws {
        let stage: Stage = try await stage(
            """
            <p>The Invoice, one in<b>voi</b>ce and INVOICES.</p>
            <p>Café in the   morning<br>sun, cafe\u{301} too. so&shy;ft &amp; ha\u{200B}rd</p>
            <div>left</div><div>right</div><p>Мой ёж и мои ежи</p>
            <p>1 &lt; 2 "quoted" \\ back</p>
            """)
        let expected: [(String, Int)] = [
            ("invoice", 3), ("INVOICE", 3), ("cafe", 2), ("CAFÉ", 2), ("in the morning", 1), ("morning sun", 1),
            ("morning  sun", 1), ("soft", 1), ("hard", 1), ("leftright", 0), ("left right", 0), ("мой", 1), ("еж", 2),
            ("1 < 2", 1), ("\"quoted\" \\", 1), ("nothing", 0), ("", 0), ("   ", 0), (".*", 0),
        ]
        for (query, count) in expected {
            let found: Int = await stage.count(query)
            XCTAssertEqual(found, count, "\(query)")
        }
        let accent: Int = await stage.count("cafe too")
        XCTAssertEqual(accent, 1, "an accent written after its letter is part of it")
        let marked: String = try await value("document.querySelector('mark[data-rimu-find]').textContent", on: stage)
        XCTAssertEqual(marked, "cafe\u{301} too")
    }

    /// Text nobody sees does not count; the app's own placeholders neither.
    func testHiddenTextIsNotFound() async throws {
        let stage: Stage = try await stage(
            """
            <div style="display:none">secret</div><div style="visibility:hidden">secret</div>
            <div style="opacity:0">secret</div><div style="max-height:0;overflow:hidden">secret</div>
            <span style="font-size:0">secret</span><span style="font-size:1px">secret</span>
            <div class="rimu-blocked"><div><span>secret</span></div></div><style>.secret{}</style>
            <p>no secret here</p>
            """)
        let found: Int = await stage.count("secret")
        XCTAssertEqual(found, 1)
    }

    /// The marks move nothing, and are all gone afterwards.
    func testMarksMoveNothingAndGo() async throws {
        let words: String = Array(repeating: "Some invoices and other words of a line", count: 40).joined(separator: " ")
        let stage: Stage = try await stage(
            "<p id=\"text\">\(words)</p><div id=\"row\" style=\"display:flex;gap:20px\">one invoice row<b>two</b></div>")
        let layout: String = """
            JSON.stringify([...document.querySelectorAll('p, div, b')].map(e => { const r = e.getBoundingClientRect(); \
            return [r.left, r.top, r.width, r.height]; }))
            """
        let markup: String = "document.body.innerHTML"
        let layoutBefore: String = try await value(layout, on: stage)
        let markupBefore: String = try await value(markup, on: stage)
        let count: Int = await stage.count("invoice")
        XCTAssertEqual(count, 41)
        _ = await FindScript.show(3, in: stage.webView)
        let layoutMarked: String = try await value(layout, on: stage)
        XCTAssertEqual(layoutMarked, layoutBefore)
        await stage.coordinator.endFind()
        let markupAfter: String = try await value(markup, on: stage)
        XCTAssertEqual(markupAfter, markupBefore)
        let nodes: Int = try await value("document.getElementById('text').childNodes.length", on: stage)
        XCTAssertEqual(nodes, 1, "the text is whole again")
    }

    /// The highlight and the outline of the current match, in the theme's
    /// colours, whatever the mail says about `mark`.
    func testLooks() async throws {
        let stage: Stage = try await stage(
            "<style>mark{background:red!important;color:white!important}</style><p>an invoice and an invoice</p>")
        _ = await stage.count("invoice")
        let place: FindScript.Place? = await FindScript.show(1, in: stage.webView)
        XCTAssertGreaterThan(try XCTUnwrap(place).rect.width, 20)
        XCTAssertEqual(place?.openedQuote, false)
        let style: (Int, String) -> String = { index, name in
            "getComputedStyle(document.querySelectorAll('mark[data-rimu-find]')[\(index)]).\(name)"
        }
        for index in 0...1 {
            let background: String = try await value(style(index, "backgroundColor"), on: stage)
            XCTAssertTrue(["rgb(197, 236, 221)", "rgb(30, 74, 66)"].contains(background), background)
        }
        let first: String = try await value(style(0, "outlineStyle"), on: stage)
        let second: String = try await value(style(1, "outlineStyle"), on: stage)
        XCTAssertEqual([first, second], ["none", "solid"])
        let none: FindScript.Place? = await FindScript.show(nil, in: stage.webView)
        XCTAssertNil(none)
        let cleared: String = try await value(style(1, "outlineStyle"), on: stage)
        XCTAssertEqual(cleared, "none")
    }

    /// The marks of the search the mail was opened from are not drawn while words are found, and come back.
    func testTheSearchsOwnMarksStepAside() async throws {
        let stage: Stage = try await stage("<p><mark class=\"rimu-match\">invoice</mark> for November</p>")
        let color: String = "getComputedStyle(document.querySelector('mark:not([data-rimu-find])')).backgroundColor"
        let before: String = try await value(color, on: stage)
        let count: Int = await stage.count("november")
        XCTAssertEqual(count, 1)
        let during: String = try await value(color, on: stage)
        XCTAssertEqual(during, "rgba(0, 0, 0, 0)")
        await stage.coordinator.endFind()
        let after: String = try await value(color, on: stage)
        XCTAssertEqual(after, before)
        XCTAssertNotEqual(after, during)
    }

    /// A match in a folded quote counts; going to it opens the quote, the
    /// view takes its new height, and the pane scrolls to the match.
    func testAMatchInAFoldedQuoteOpensIt() async throws {
        let dots: String = "<span></span><span></span><span></span></summary>"
        let stage: Stage = try await stage(
            "<p>Thursday works.</p>\(QuoteFolding.openPrefix)1\(QuoteFolding.closedSuffix)\(dots)"
                + "<p style=\"height:900px\">Hello</p><p>the invoice</p><p style=\"height:600px\">Bye</p></details>")
        let folded: CGFloat = try XCTUnwrap(stage.heights.last)
        let count: Int = await stage.count("invoice")
        XCTAssertEqual(count, 1)
        let grown: XCTestExpectation = expectation(description: "the height with the quote open")
        stage.measured = grown
        await stage.coordinator.showMatch(0, reveals: true)
        await fulfillment(of: [grown], timeout: 15)
        XCTAssertGreaterThan(try XCTUnwrap(stage.heights.last), folded + 1_400)
        let deadline: Date = Date().addingTimeInterval(5)
        while stage.scrollView.contentView.bounds.minY < 500, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let place: FindScript.Place? = await FindScript.show(0, in: stage.webView)
        let top: CGFloat = try XCTUnwrap(place).rect.minY
        let visible: CGRect = stage.scrollView.contentView.bounds
        XCTAssertGreaterThan(top, visible.minY + PinnedHeader.height)
        XCTAssertLessThan(top, visible.maxY)
    }

    /// A very common letter is counted up to the limit, quickly.
    func testALongMailIsQuick() async throws {
        let paragraph: String = "<p>\(Array(repeating: "Some invoices and other words", count: 20).joined(separator: " "))</p>"
        let stage: Stage = try await stage(String(repeating: paragraph, count: 400))
        let start: Date = Date()
        let common: Int = await stage.count("e")
        XCTAssertEqual(common, FindScript.maxMatches)
        let rare: Int = await stage.count("nowhere")
        XCTAssertEqual(rare, 0)
        XCTAssertLessThan(Date().timeIntervalSince(start), TestPace.limit(3, onGitHub: 15))
    }

    /// When the pane has to scroll, and where to.
    func testScrollOffset() {
        let offset: (CGFloat, CGFloat, CGFloat) -> CGFloat? = { top, visibleTop, contentHeight in
            MatchScroll.offset(
                matchTop: top, matchBottom: top + 18, visibleTop: visibleTop, visibleHeight: 800, contentHeight: contentHeight,
                topInset: 52)
        }
        XCTAssertNil(offset(300, 0, 5_000), "in view")
        XCTAssertNil(offset(10, 0, 5_000), "nothing covers the top while the pane is at its top")
        XCTAssertEqual(offset(2_000, 0, 5_000), 2_009 - 426)
        XCTAssertEqual(offset(1_020, 1_000, 5_000), 1_029 - 426, "under the pinned header")
        XCTAssertEqual(offset(100, 1_000, 5_000), 0, "never above the top")
        XCTAssertEqual(offset(4_950, 1_000, 5_000), 4_200, "never past the end")
        XCTAssertNil(offset(4_990, 4_200, 5_000), "as far down as it goes")
    }
}
