import AppKit
import PDFKit
import RimuCore
import WebKit
import XCTest

@testable import RimuUI

/// A message web view that showed one mail and is handed to the next
/// (`MessageWebViewPool`): the next mail is shown as in a new view, and
/// nothing of the first reaches it.
///
/// Each test drives the message view's own code (`makeCoordinator`,
/// `makeWebView`, `update` and `dismantleNSView`) on a real web view in a
/// window, with a pool of its own. The documents are the core's real head
/// (its stylesheet and Content-Security-Policy, from a core in a temporary
/// data directory, never the user's) around a test body, as in
/// `BodyFitWebTests`.
@MainActor
final class WebViewReuseTests: XCTestCase {
    /// A window in which message bodies are shown one after another.
    @MainActor
    private final class Desk {
        /// Keeps the web views in a window.
        let window: NSWindow
        /// The web views' parent.
        let container: NSView
        /// Lends the web views.
        let pool: MessageWebViewPool
        /// The width bodies are shown at.
        let width: CGFloat

        /// Make a desk.
        ///
        /// - Parameters:
        ///   - spares: How many web views the pool keeps (0: every body gets a new one).
        ///   - width: The width bodies are shown at.
        ///   - appearance: The window's appearance.
        init(spares: Int, width: CGFloat = 600, appearance: NSAppearance.Name = .aqua) {
            self.width = width
            pool = MessageWebViewPool(
                capacity: spares, refillDelay: nil,
                makeKit: { MessageWebViewKit(navigationGuard: NavigationGuard(openExternally: { _ in })) })
            let frame: CGRect = CGRect(x: 0, y: 0, width: width, height: 300)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            container = NSView(frame: frame)
            window.contentView = container
        }
    }

    /// One message body on a desk: what the reading pane holds for it.
    @MainActor
    private final class Showing {
        /// The body's coordinator.
        let coordinator: MessageWebView.Coordinator
        /// The kit it borrowed.
        let kit: MessageWebViewKit
        /// The web view.
        let webView: MessageWebView.FittingWebView
        /// The width the body is shown at.
        let width: CGFloat
        /// The heights reported (collapses left out).
        var heights: [CGFloat] = []
        /// The links reported as hovered.
        var hovers: [String?] = []
        /// Fulfilled by the next reported height.
        var measured: XCTestExpectation?

        /// Keep a body's parts.
        ///
        /// - Parameters:
        ///   - coordinator: The coordinator.
        ///   - kit: Its kit.
        ///   - width: The width the body is shown at.
        init(coordinator: MessageWebView.Coordinator, kit: MessageWebViewKit, width: CGFloat) {
            self.coordinator = coordinator
            self.kit = kit
            self.webView = kit.webView
            self.width = width
        }

        /// Take a reported height the way the layout does.
        ///
        /// - Parameter height: 1 for the measuring collapse, else the content height.
        func report(_ height: CGFloat) {
            if height <= BodyLayout.collapsedHeight {
                webView.setFrameSize(NSSize(width: width, height: MessageWebView.Coordinator.collapsedHeight))
            } else {
                webView.setFrameSize(NSSize(width: width, height: height))
                heights.append(height)
                measured?.fulfill()
                measured = nil
            }
        }
    }

    /// The core's document head, read once.
    private static var cachedHead: String?

    /// The core's document head: its Content-Security-Policy and base stylesheet.
    ///
    /// - Returns: The document up to and including `</head>`.
    private func head() throws -> String {
        if let cached = Self.cachedHead {
            return cached
        }
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-reuse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let preview: String = service.previewMarkdown(markdown: "x")
        let end: Range<String.Index> = try XCTUnwrap(preview.range(of: "</head>"))
        XCTAssertTrue(preview.contains("Content-Security-Policy"), "the core's head carries the policy")
        let head: String = String(preview[..<end.upperBound])
        Self.cachedHead = head
        return head
    }

    /// Wrap a body in the core's document.
    ///
    /// - Parameter body: The body's HTML.
    /// - Returns: The document, as the core writes one for HTML mail.
    private func document(body: String) throws -> String {
        try head() + "\n<body>\n\(body)\n</body>\n</html>\n"
    }

    /// A short reply.
    private static let reply: String = "<p id=\"reply\">Thursday at ten works for me.</p><p>Best,<br>Maren</p>"

    /// A mail laid out as a table of a fixed width.
    ///
    /// - Parameters:
    ///   - width: The table's width in CSS pixels.
    ///   - rows: How many rows it has.
    /// - Returns: The body's HTML.
    private static func table(width: Int, rows: Int = 6) -> String {
        let row: String =
            "<tr><td style=\"padding:12px;font-size:15px;line-height:22px\">The last caisson was floated into place on Tuesday, "
            + "and the swell inside the basin is already half of what it was.</td></tr>"
        return "<table width=\"\(width)\" cellpadding=\"0\" cellspacing=\"0\" style=\"width:\(width)px\">"
            + String(repeating: row, count: rows) + "</table>"
    }

    /// Show a document on a desk the way the reading pane does (take a web
    /// view, wire it, load the document) and wait for its measured height.
    ///
    /// - Parameters:
    ///   - document: The document.
    ///   - messageID: Its message.
    ///   - darkenedPane: The pane colour to darken onto; `nil` shows the document as it is.
    ///   - loader: Serves `rimu-cid:` images.
    ///   - lifter: Lifts dark pictures; by default one that fetches nothing.
    ///   - patience: How long the body waits for its load; `nil` for the usual time.
    ///   - desk: The desk.
    /// - Returns: The body, loaded and measured.
    private func present(
        _ document: String, messageID: UInt64 = 1, darkenedPane: ThemeColor? = nil,
        loader: @escaping CIDSchemeHandler.Loader = { _, _ in nil },
        lifter: ImageLifter = ImageLifter(fetch: { _ in nil }), patience: Duration? = nil, on desk: Desk
    ) async throws -> Showing {
        var showing: Showing?
        let view: MessageWebView = MessageWebView(
            document: document, messageID: messageID, loader: loader,
            onContentHeight: { height in showing?.report(height) },
            darkenedPane: darkenedPane,
            onLinkHover: { href in showing?.hovers.append(href) },
            pool: desk.pool)
        let coordinator: MessageWebView.Coordinator = view.makeCoordinator()
        coordinator.imageLifter = lifter
        if let patience {
            coordinator.patience = patience
        }
        let kit: MessageWebViewKit = try XCTUnwrap(coordinator.kit)
        let webView: MessageWebView.FittingWebView = view.makeWebView(coordinator: coordinator)
        XCTAssertTrue(webView === kit.webView)
        let made: Showing = Showing(coordinator: coordinator, kit: kit, width: desk.width)
        showing = made
        desk.container.addSubview(webView)
        webView.setFrameSize(NSSize(width: desk.width, height: 300))
        let measured: XCTestExpectation = expectation(description: "measured")
        made.measured = measured
        view.update(webView, coordinator: coordinator)
        await fulfillment(of: [measured], timeout: 15)
        return made
    }

    /// Take a body off a desk the way SwiftUI does when its view goes away,
    /// and wait until the pool has dealt with the web view.
    ///
    /// - Parameters:
    ///   - showing: The body.
    ///   - desk: Its desk.
    private func close(_ showing: Showing, on desk: Desk) async {
        MessageWebView.dismantleNSView(showing.webView, coordinator: showing.coordinator)
        showing.webView.removeFromSuperview()
        await desk.pool.settle()
    }

    /// Evaluate an expression in the page's own world.
    ///
    /// - Parameters:
    ///   - expression: A JavaScript expression.
    ///   - webView: The web view.
    /// - Returns: Its value.
    private func value<T>(_ expression: String, in webView: WKWebView) async throws -> T {
        let result: Any? = try await webView.evaluateJavaScript(expression, in: nil, contentWorld: .page)
        return try XCTUnwrap(result as? T, expression)
    }

    /// The text of the page as WebKit prints it.
    ///
    /// - Parameter webView: The web view.
    /// - Returns: The text of the page's PDF export.
    private func printedText(of webView: WKWebView) async throws -> String {
        let data: Data = try await webView.pdf(configuration: WKPDFConfiguration())
        return try XCTUnwrap(PDFDocument(data: data)).string ?? ""
    }

    /// A transparent PNG with a black disc: a dark logo.
    ///
    /// - Returns: The PNG's bytes.
    private static func darkLogo() throws -> Data {
        let size: Int = 40
        let bitmap: NSBitmapImageRep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context: NSGraphicsContext = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.black.setFill()
        NSBezierPath(ovalIn: NSRect(x: 6, y: 6, width: size - 12, height: size - 12)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    /// The second mail in a reused view shows its own document and nothing
    /// of the first: not in the page, not in what WebKit prints, and the
    /// spare in between holds the empty document.
    func testReusedViewShowsOnlyTheNewDocument() async throws {
        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let first: Showing = try await present(
            try document(body: "<p id=\"secret\">ALPHA-LEDGER 4471</p><p style=\"height:900px\">tall</p>"), messageID: 1, on: desk)
        let firstText: String = try await value("document.body.innerText", in: first.webView)
        XCTAssertTrue(firstText.contains("ALPHA-LEDGER"))
        await close(first, on: desk)
        XCTAssertEqual(desk.pool.spareCount, 1)
        let spare: String = try await value("document.documentElement.outerHTML", in: first.webView)
        XCTAssertEqual(spare, "<html><head></head><body></body></html>", "a spare holds the empty document")
        XCTAssertNil(first.webView.superview, "and is in no window")

        let second: Showing = try await present(try document(body: Self.reply), messageID: 2, on: desk)
        defer { MessageWebView.dismantleNSView(second.webView, coordinator: second.coordinator) }
        XCTAssertTrue(second.kit === first.kit, "the same web view shows the second mail")
        let page: String = try await value("document.documentElement.outerHTML", in: second.webView)
        XCTAssertTrue(page.contains("Thursday at ten"))
        XCTAssertFalse(page.contains("ALPHA-LEDGER"))
        let hasSecret: Bool = try await value("document.getElementById('secret') !== null", in: second.webView)
        XCTAssertFalse(hasSecret)
        let printed: String = try await printedText(of: second.webView)
        XCTAssertTrue(printed.contains("Thursday at ten"), printed)
        XCTAssertFalse(printed.contains("ALPHA"), printed)
        XCTAssertEqual(first.heights.count, 1, "the first mail's owner heard nothing more")
        XCTAssertLessThan(try XCTUnwrap(second.heights.last), 300, "the short reply is not as tall as the first mail")
    }

    /// A mail measures the same in a reused view as in a new one, at the
    /// same page zoom: a short reply, a table that fits and a table that is
    /// zoomed out, each after a mail that left the view zoomed out and
    /// scrolling sideways.
    func testHeightAndZoomMatchANewView() async throws {
        let bodies: [(name: String, body: String)] = [
            ("reply", Self.reply),
            ("table", Self.table(width: 560, rows: 12)),
            ("wide", Self.table(width: 900, rows: 12)),
        ]
        for entry in bodies {
            let mail: String = try document(body: entry.body)
            let fresh: Desk = Desk(spares: 0)
            let new: Showing = try await present(mail, on: fresh)
            let newHeight: CGFloat = try XCTUnwrap(new.heights.last)
            let newZoom: CGFloat = new.webView.pageZoom
            await close(new, on: fresh)
            fresh.window.close()

            let desk: Desk = Desk(spares: 1)
            let before: Showing = try await present(try document(body: Self.table(width: 2000, rows: 40)), on: desk)
            XCTAssertEqual(before.webView.pageZoom, 0.6, accuracy: 0.001)
            await close(before, on: desk)
            let reused: Showing = try await present(mail, messageID: 2, on: desk)
            XCTAssertTrue(reused.kit === before.kit, entry.name)
            XCTAssertEqual(try XCTUnwrap(reused.heights.last), newHeight, accuracy: 0.5, entry.name)
            XCTAssertEqual(reused.webView.pageZoom, newZoom, accuracy: 0.001, entry.name)
            XCTAssertEqual(reused.heights.count, 1, entry.name)
            await close(reused, on: desk)
            desk.window.close()
        }
    }

    /// A wide mail's page zoom, its sideways scrolling and the parent
    /// scrolling are gone from the view before the next mail gets it.
    func testZoomAndSidewaysScrollingDoNotCarryOver() async throws {
        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let wide: Showing = try await present(try document(body: Self.table(width: 2000)), on: desk)
        XCTAssertEqual(wide.webView.pageZoom, 0.6, accuracy: 0.001)
        XCTAssertTrue(wide.webView.scrollsSideways)
        XCTAssertTrue(wide.webView.passesScrollToParent)
        await close(wide, on: desk)
        XCTAssertEqual(wide.webView.pageZoom, 1, accuracy: 0.001)
        XCTAssertFalse(wide.webView.scrollsSideways)
        XCTAssertFalse(wide.webView.passesScrollToParent)
        XCTAssertNil(wide.webView.appearance)
        XCTAssertNil(wide.webView.onSizeChange)

        let next: Showing = try await present(try document(body: Self.reply), messageID: 2, on: desk)
        defer { MessageWebView.dismantleNSView(next.webView, coordinator: next.coordinator) }
        XCTAssertTrue(next.kit === wide.kit)
        XCTAssertEqual(next.webView.pageZoom, 1, accuracy: 0.001)
        XCTAssertFalse(next.webView.scrollsSideways)
        let overflow: Double = try await value(
            "document.documentElement.scrollWidth - document.documentElement.clientWidth", in: next.webView)
        XCTAssertEqual(overflow, 0, "the reply is laid out at the view's width")
    }

    /// A darkened mail followed by one shown as it is: the second keeps its
    /// own colours in the same view.
    func testDarkeningDoesNotCarryOver() async throws {
        let pane: ThemeColor = BodyPaper.paneColor(in: BuiltInThemes.arctic.dark)
        let body: String = "<div id=\"box\" style=\"background:#ffffff;color:#333333\">Quarterly figures</div>"
        let desk: Desk = Desk(spares: 1, appearance: .darkAqua)
        defer { desk.window.close() }
        let darkened: Showing = try await present(try document(body: body), darkenedPane: pane, on: desk)
        let dark: String = try await value("getComputedStyle(document.getElementById('box')).backgroundColor", in: darkened.webView)
        XCTAssertNotEqual(dark, "rgb(255, 255, 255)", "the first mail is darkened")
        await close(darkened, on: desk)

        let plain: Showing = try await present(try document(body: body), messageID: 2, on: desk)
        defer { MessageWebView.dismantleNSView(plain.webView, coordinator: plain.coordinator) }
        XCTAssertTrue(plain.kit === darkened.kit)
        try await Task.sleep(for: .milliseconds(200))
        let kept: String = try await value("getComputedStyle(document.getElementById('box')).backgroundColor", in: plain.webView)
        XCTAssertEqual(kept, "rgb(255, 255, 255)", "the second mail is shown as it is")
        let darkenWorld: Any? = try? await plain.webView.evaluateJavaScript(
            "typeof rimuSetLifted", in: nil, contentWorld: DarkenScript.world)
        XCTAssertEqual(darkenWorld as? String, "undefined", "the darkening script did not run in the second mail")
    }

    /// A mail whose document has not even begun to arrive when the body runs
    /// out of patience is darkened all the same once it is there.
    func testAMailThatArrivesLateIsDarkened() async throws {
        let pane: ThemeColor = BodyPaper.paneColor(in: BuiltInThemes.arctic.dark)
        let body: String = "<div id=\"box\" style=\"background:#ffffff;color:#333333\">Quarterly figures</div>"
        let desk: Desk = Desk(spares: 1, appearance: .darkAqua)
        defer { desk.window.close() }
        let first: Showing = try await present(try document(body: body), darkenedPane: pane, on: desk)
        await close(first, on: desk)

        let late: Showing = try await present(
            try document(body: body), messageID: 2, darkenedPane: pane, patience: .zero, on: desk)
        defer { MessageWebView.dismantleNSView(late.webView, coordinator: late.coordinator) }
        let color: String = "document.getElementById('box') && getComputedStyle(document.getElementById('box')).backgroundColor"
        var shown: String?
        for _ in 0..<250 where shown == nil || shown == "rgb(255, 255, 255)" {
            try await Task.sleep(for: .milliseconds(20))
            shown = try? await late.webView.evaluateJavaScript(color, in: nil, contentWorld: .page) as? String
        }
        XCTAssertNotNil(shown, "the mail arrived")
        XCTAssertNotEqual(shown, "rgb(255, 255, 255)", "the late mail is darkened")
    }

    /// A picture of the first mail that is lifted late (its bytes arrive
    /// after the view went to the next mail) is not put into the next mail,
    /// even when that mail is darkened too and has a picture in the same place.
    func testLateLiftOfTheOldMailIsNotApplied() async throws {
        let pane: ThemeColor = BodyPaper.paneColor(in: BuiltInThemes.arctic.dark)
        let png: Data = try Self.darkLogo()
        let body: String =
            "<div style=\"background:#ffffff;color:#333333\"><img id=\"logo\" src=\"rimu-cid:logo\" width=\"40\" height=\"40\"> Acme</div>"
        let mail: String = try document(body: body)
        let desk: Desk = Desk(spares: 1, appearance: .darkAqua)
        defer { desk.window.close() }

        // The first mail's loader answers the page at once and keeps the lifting waiting.
        let firstCalls: LockedBox<Int> = LockedBox(0)
        let gate: Gate = Gate()
        let first: Showing = try await present(
            mail, messageID: 1, darkenedPane: pane,
            loader: { _, _ in
                let call: Int = bump(firstCalls)
                if call > 1 {
                    await gate.wait()
                }
                return InlineImage(mime: "image/png", data: png)
            }, on: desk)
        for _ in 0..<200 where firstCalls.value < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(firstCalls.value, 2, "the lifting asked for the picture and waits")
        await close(first, on: desk)

        // The second mail's own lifting finds no bytes, so its picture must stay.
        let secondCalls: LockedBox<Int> = LockedBox(0)
        let second: Showing = try await present(
            mail, messageID: 2, darkenedPane: pane,
            loader: { _, _ in
                let call: Int = bump(secondCalls)
                return call > 1 ? nil : InlineImage(mime: "image/png", data: png)
            }, on: desk)
        defer { MessageWebView.dismantleNSView(second.webView, coordinator: second.coordinator) }
        XCTAssertTrue(second.kit === first.kit)
        for _ in 0..<200 where secondCalls.value < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let ready: Any? = try? await second.webView.evaluateJavaScript(
            "typeof rimuSetLifted", in: nil, contentWorld: DarkenScript.world)
        XCTAssertEqual(ready as? String, "function", "the second mail could take a lifted picture")

        await gate.open()
        try await Task.sleep(for: .milliseconds(400))
        let source: String = try await value("document.getElementById('logo').getAttribute('src')", in: second.webView)
        XCTAssertEqual(source, "rimu-cid:logo", "the first mail's late picture did not land in the second")
        XCTAssertEqual(firstCalls.value, 2, "and the first mail's loader was not asked again")
    }

    /// A cookie stored while the first mail was shown, and every other
    /// website data record, is gone before the next mail gets the view.
    func testDataStoreIsEmptiedBetweenMails() async throws {
        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let first: Showing = try await present(try document(body: Self.reply), on: desk)
        let store: WKWebsiteDataStore = first.webView.configuration.websiteDataStore
        XCTAssertFalse(store.isPersistent)
        let cookie: HTTPCookie = try XCTUnwrap(
            HTTPCookie(properties: [
                .domain: "tracker.example", .path: "/", .name: "uid", .value: "mail-one", .secure: "TRUE",
                .expires: Date().addingTimeInterval(86_400),
            ]))
        await store.httpCookieStore.setCookie(cookie)
        let stored: [HTTPCookie] = await store.httpCookieStore.allCookies()
        XCTAssertEqual(stored.map(\.name), ["uid"])
        await close(first, on: desk)

        let second: Showing = try await present(try document(body: Self.reply), messageID: 2, on: desk)
        defer { MessageWebView.dismantleNSView(second.webView, coordinator: second.coordinator) }
        XCTAssertTrue(second.kit === first.kit)
        XCTAssertTrue(second.webView.configuration.websiteDataStore === store, "the view keeps its own store")
        let left: [HTTPCookie] = await store.httpCookieStore.allCookies()
        XCTAssertEqual(left, [], "the cookie is gone")
        let records: [WKWebsiteDataRecord] = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        XCTAssertEqual(records.map(\.displayName), [], "no website data is left")
    }

    /// Only the finish of the load the coordinator started counts: a finish
    /// that belongs to another load (the empty document a reused view held,
    /// or an earlier mail) does not make the new mail count as loaded.
    func testFinishOfAnotherLoadIsNotTaken() async throws {
        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let first: Showing = try await present(try document(body: Self.reply), on: desk)
        await close(first, on: desk)

        let view: MessageWebView = MessageWebView(
            document: try document(body: Self.table(width: 560)), messageID: 2, loader: { _, _ in nil },
            onContentHeight: { _ in }, pool: desk.pool)
        let coordinator: MessageWebView.Coordinator = view.makeCoordinator()
        let webView: MessageWebView.FittingWebView = view.makeWebView(coordinator: coordinator)
        defer { MessageWebView.dismantleNSView(webView, coordinator: coordinator) }
        XCTAssertTrue(coordinator.kit === first.kit)
        desk.container.addSubview(webView)
        view.update(webView, coordinator: coordinator)
        XCTAssertFalse(coordinator.finished)
        // A finish WebKit reports for some other navigation of this view.
        coordinator.navigationGuard.webView(webView, didFinish: nil)
        XCTAssertFalse(coordinator.finished, "another load's finish is not the new mail's")
        for _ in 0..<500 where !coordinator.finished {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(coordinator.finished, "the mail's own finish is")

        // The first mail's coordinator let go: nothing reaches it, and it loads nothing.
        XCTAssertTrue(first.coordinator.isDetached)
        first.coordinator.load(document: "<html><body>stale</body></html>", messageID: 1, into: webView)
        try await Task.sleep(for: .milliseconds(100))
        let text: String = try await value("document.body.innerText", in: webView)
        XCTAssertFalse(text.contains("stale"))
    }

    /// Hovered links and opened quotes are reported to the mail now shown,
    /// never to the one the view showed before.
    func testHoverAndQuoteReportsGoToTheNewOwner() async throws {
        let dots: String = "<span></span><span></span><span></span></summary>"
        let body: String =
            "<p><a id=\"link\" href=\"https://shop.example/a\">Shop</a></p>"
            + "\(QuoteFolding.openPrefix)1\(QuoteFolding.closedSuffix)\(dots)<p style=\"height:200px\">Quoted</p></details>"
        let mail: String = try document(body: body)
        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let first: Showing = try await present(mail, on: desk)
        _ = try await first.webView.evaluateJavaScript(
            "document.getElementById('link').dispatchEvent(new MouseEvent('mouseover', {bubbles: true})); 0",
            in: nil, contentWorld: .page)
        for _ in 0..<200 where first.hovers.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(first.hovers, ["https://shop.example/a"])
        await close(first, on: desk)
        XCTAssertEqual(first.hovers, ["https://shop.example/a", nil], "closing tells the first owner nothing is hovered")
        let firstHeights: Int = first.heights.count

        let second: Showing = try await present(mail, messageID: 2, on: desk)
        defer { MessageWebView.dismantleNSView(second.webView, coordinator: second.coordinator) }
        XCTAssertTrue(second.kit === first.kit)
        _ = try await second.webView.evaluateJavaScript(
            "document.getElementById('link').dispatchEvent(new MouseEvent('mouseover', {bubbles: true})); 0",
            in: nil, contentWorld: .page)
        for _ in 0..<200 where second.hovers.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(second.hovers, ["https://shop.example/a"])
        XCTAssertEqual(first.hovers.count, 2, "the first owner hears nothing of the second mail")

        let folded: CGFloat = try XCTUnwrap(second.heights.last)
        let opened: XCTestExpectation = expectation(description: "height after the quote opened")
        second.measured = opened
        _ = try await second.webView.evaluateJavaScript(
            "document.querySelector('details[data-rimu-level=\"1\"] > summary').click(); 0", in: nil, contentWorld: .page)
        await fulfillment(of: [opened], timeout: 15)
        XCTAssertGreaterThan(try XCTUnwrap(second.heights.last), folded + 150, "the second owner gets the new height")
        XCTAssertEqual(first.heights.count, firstHeights, "the first owner does not")
    }

    /// Inline images of the second mail are asked of its own loader with
    /// its own message, never of the first mail's.
    func testInlineImagesComeFromTheNewMessage() async throws {
        let png: Data = try Self.darkLogo()
        let mail: String = try document(body: "<p><img id=\"logo\" src=\"rimu-cid:logo\" width=\"40\" height=\"40\"></p>")
        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let firstAsked: LockedBox<[String]> = LockedBox([])
        let first: Showing = try await present(
            mail, messageID: 11,
            loader: { message, contentID in
                firstAsked.update { $0.append("\(message.map(String.init) ?? "nil")/\(contentID)") }
                return InlineImage(mime: "image/png", data: png)
            }, on: desk)
        XCTAssertEqual(firstAsked.value, ["11/logo"])
        await close(first, on: desk)
        XCTAssertNil(first.kit.schemeHandler.messageID, "a spare serves no message")
        let none: InlineImage? = await first.kit.schemeHandler.image(for: try XCTUnwrap(URL(string: "rimu-cid:logo")))
        XCTAssertNil(none, "and has no images")

        let secondAsked: LockedBox<[String]> = LockedBox([])
        let second: Showing = try await present(
            mail, messageID: 22,
            loader: { message, contentID in
                secondAsked.update { $0.append("\(message.map(String.init) ?? "nil")/\(contentID)") }
                return InlineImage(mime: "image/png", data: png)
            }, on: desk)
        defer { MessageWebView.dismantleNSView(second.webView, coordinator: second.coordinator) }
        XCTAssertTrue(second.kit === first.kit)
        XCTAssertEqual(secondAsked.value, ["22/logo"])
        XCTAssertEqual(firstAsked.value, ["11/logo"], "the first mail's loader is not asked again")
        let width: Double = try await value("document.getElementById('logo').naturalWidth", in: second.webView)
        XCTAssertEqual(width, 40, "the picture loaded")
    }

    /// A view whose mail was allowed remote content is not handed to the
    /// next mail: it is retired, and the next mail gets another view.
    func testViewThatShowedRemoteContentIsNotReused() async throws {
        let blocked: String = try document(body: Self.reply)
        XCTAssertFalse(MessageWebViewPool.mayReachTheNetwork(blocked), "the core's default policy keeps every load in the app")
        let allowed: String = blocked.replacingOccurrences(of: "img-src data: rimu-cid:", with: "img-src data: rimu-cid: https:")
        XCTAssertNotEqual(allowed, blocked)
        XCTAssertTrue(MessageWebViewPool.mayReachTheNetwork(allowed))
        XCTAssertTrue(MessageWebViewPool.mayReachTheNetwork("<html><body>no policy</body></html>"))

        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let remote: Showing = try await present(allowed, on: desk)
        XCTAssertTrue(remote.coordinator.allowedRemoteContent)
        await close(remote, on: desk)
        XCTAssertEqual(desk.pool.spareCount, 0)
        XCTAssertFalse(remote.kit.isUsable, "the view is retired")

        let next: Showing = try await present(blocked, messageID: 2, on: desk)
        XCTAssertFalse(next.kit === remote.kit)
        XCTAssertFalse(next.coordinator.allowedRemoteContent)
        await close(next, on: desk)
        XCTAssertEqual(desk.pool.spareCount, 1, "a view whose mail stayed inside the app is kept")
    }

    /// A body taken down twice, or taken down right after its load began,
    /// does no harm: the view's next mail still loads and is measured, and
    /// the pool is not held up.
    func testTakingDownTwiceOrEarlyDoesNoHarm() async throws {
        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let mail: String = try document(body: Self.reply)
        let first: Showing = try await present(mail, on: desk)
        await close(first, on: desk)
        let second: Showing = try await present(try document(body: Self.table(width: 560)), messageID: 2, on: desk)
        XCTAssertTrue(second.kit === first.kit)
        // The first body is taken down again while the second has the view.
        MessageWebView.dismantleNSView(first.webView, coordinator: first.coordinator)
        first.coordinator.detach()
        first.coordinator.release()
        XCTAssertTrue(second.kit.isLent, "the view stays the second mail's")
        XCTAssertEqual(desk.pool.preparingCount, 0)
        let again: XCTestExpectation = expectation(description: "the second mail still loads and is measured")
        second.measured = again
        second.coordinator.load(document: mail, messageID: 3, into: second.webView)
        await fulfillment(of: [again], timeout: 15)
        await close(second, on: desk)
        XCTAssertEqual(desk.pool.spareCount, 1)

        // A body whose view goes away in the turn its load began.
        let view: MessageWebView = MessageWebView(
            document: mail, messageID: 4, loader: { _, _ in nil }, onContentHeight: { _ in }, pool: desk.pool)
        let coordinator: MessageWebView.Coordinator = view.makeCoordinator()
        let webView: MessageWebView.FittingWebView = view.makeWebView(coordinator: coordinator)
        desk.container.addSubview(webView)
        view.update(webView, coordinator: coordinator)
        MessageWebView.dismantleNSView(webView, coordinator: coordinator)
        webView.removeFromSuperview()
        let begin: ContinuousClock.Instant = ContinuousClock.now
        await desk.pool.settle()
        XCTAssertLessThan(ContinuousClock.now - begin, .seconds(2), "the pool does not wait out its timeout")
        let last: Showing = try await present(try document(body: "<p>DELTA</p>"), messageID: 5, on: desk)
        let text: String = try await value("document.body.innerText", in: last.webView)
        XCTAssertTrue(text.contains("DELTA"))
        XCTAssertFalse(text.contains("Thursday"))
        await close(last, on: desk)
    }

    /// A spare view loads a mail within a few milliseconds, which can be
    /// before SwiftUI has put the view into its window and given it a
    /// width. Nothing is measured until then (at no width a mail comes out
    /// many times too tall), and once the view is laid out the mail gets
    /// the height it has in a new view.
    func testBodyLoadedBeforeItIsLaidOutIsMeasuredOnceItIs() async throws {
        let paragraph: String =
            "<p>After two winters of work the last caisson was floated into place on Tuesday, and the pilots say the swell "
            + "inside the basin is already half of what it was.</p>"
        let mail: String = try document(body: String(repeating: paragraph, count: 30))
        let fresh: Desk = Desk(spares: 0)
        let new: Showing = try await present(mail, on: fresh)
        let expected: CGFloat = try XCTUnwrap(new.heights.last)
        await close(new, on: fresh)
        fresh.window.close()

        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        desk.pool.prewarm(1)
        await desk.pool.settle()
        XCTAssertEqual(desk.pool.spareCount, 1)

        final class Layout {
            var isLaidOut: Bool = false
            var webView: MessageWebView.FittingWebView?
            var reported: [CGFloat] = []
        }
        let layout: Layout = Layout()
        let view: MessageWebView = MessageWebView(
            document: mail, messageID: 2, loader: { _, _ in nil },
            onContentHeight: { height in
                layout.reported.append(height)
                // Until SwiftUI lays the body out, a reported height changes no frame.
                guard layout.isLaidOut, let webView = layout.webView else {
                    return
                }
                let collapsed: Bool = height <= BodyLayout.collapsedHeight
                webView.setFrameSize(NSSize(width: 600, height: collapsed ? MessageWebView.Coordinator.collapsedHeight : height))
            }, pool: desk.pool)
        let coordinator: MessageWebView.Coordinator = view.makeCoordinator()
        let webView: MessageWebView.FittingWebView = view.makeWebView(coordinator: coordinator)
        defer { MessageWebView.dismantleNSView(webView, coordinator: coordinator) }
        layout.webView = webView
        XCTAssertNil(webView.window)
        XCTAssertEqual(webView.frame.width, 0)
        view.update(webView, coordinator: coordinator)
        for _ in 0..<500 where !coordinator.finished {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(coordinator.finished)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(layout.reported.filter { $0 > BodyLayout.collapsedHeight }, [], "nothing is measured before the view is laid out")

        layout.isLaidOut = true
        desk.container.addSubview(webView)
        webView.setFrameSize(NSSize(width: 600, height: MessageWebView.Coordinator.collapsedHeight))
        for _ in 0..<500 where !layout.reported.contains(where: { $0 > BodyLayout.collapsedHeight }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let measured: [CGFloat] = layout.reported.filter { $0 > BodyLayout.collapsedHeight }
        XCTAssertEqual(try XCTUnwrap(measured.first), expected, accuracy: 0.5, "the first height reported is the right one")
    }

    /// A mail whose load does not end (a picture that does not come) is
    /// shown as far as it got once the body is out of patience, and
    /// measured again when the load does end.
    func testBodyWhoseLoadDoesNotEndIsShownAfterAWhile() async throws {
        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let picture: Data = try Self.darkLogo()
        let mail: String = try document(body: "<p>Hello</p><img src=\"rimu-cid:late\"><p>Bye</p>")
        let begin: ContinuousClock.Instant = ContinuousClock.now
        let showing: Showing = try await present(
            mail,
            loader: { _, _ in
                try? await Task.sleep(for: .milliseconds(1500))
                return InlineImage(mime: "image/png", data: picture)
            }, patience: .milliseconds(300), on: desk)
        let waited: Duration = ContinuousClock.now - begin
        XCTAssertGreaterThan(waited, .milliseconds(250))
        XCTAssertLessThan(waited, .milliseconds(1200), "shown before the picture came")
        XCTAssertTrue(showing.coordinator.finished)
        let early: CGFloat = try XCTUnwrap(showing.heights.last)

        let again: XCTestExpectation = expectation(description: "measured again")
        showing.measured = again
        await fulfillment(of: [again], timeout: 10)
        XCTAssertGreaterThan(try XCTUnwrap(showing.heights.last), early, "the picture that came made the mail taller")
        await close(showing, on: desk)
    }

    /// A mail that loads in time is measured once: running out of patience
    /// later changes nothing.
    func testPatienceLeavesALoadedBodyAlone() async throws {
        let desk: Desk = Desk(spares: 1)
        defer { desk.window.close() }
        let showing: Showing = try await present(try document(body: Self.table(width: 560)), patience: .milliseconds(300), on: desk)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(showing.heights.count, 1)
        await close(showing, on: desk)
    }

    /// The pool keeps two spares of four views given back, and a spare
    /// whose content process ended is dropped, as is a lent one given back
    /// after its process ended.
    func testPoolKeepsTwoSparesAndDropsATerminatedView() async throws {
        let desk: Desk = Desk(spares: 2)
        defer { desk.window.close() }
        let mail: String = try document(body: Self.reply)
        var shown: [Showing] = []
        for index in 0..<4 {
            shown.append(try await present(mail, messageID: UInt64(index + 1), on: desk))
        }
        XCTAssertEqual(Set(shown.map { ObjectIdentifier($0.kit) }).count, 4, "four bodies at once have four views")
        for showing in shown {
            MessageWebView.dismantleNSView(showing.webView, coordinator: showing.coordinator)
        }
        await desk.pool.settle()
        XCTAssertEqual(desk.pool.spareCount, 2)
        XCTAssertEqual(shown.filter { $0.kit.isUsable }.count, 2, "the other two were retired")

        // WebKit reports that a spare's content process ended.
        let spare: MessageWebViewKit = try XCTUnwrap(shown.first { $0.kit.isUsable }).kit
        spare.navigationGuard.webViewWebContentProcessDidTerminate(spare.webView)
        XCTAssertEqual(desk.pool.spareCount, 1)
        XCTAssertFalse(spare.isUsable)

        let next: Showing = try await present(mail, messageID: 9, on: desk)
        XCTAssertFalse(next.kit === spare)
        XCTAssertEqual(desk.pool.spareCount, 0)
        next.kit.navigationGuard.webViewWebContentProcessDidTerminate(next.webView)
        await close(next, on: desk)
        XCTAssertEqual(desk.pool.spareCount, 0, "a view whose process ended while lent is not kept")
        XCTAssertFalse(next.kit.isUsable)
    }
}

/// Count one more call in a box.
///
/// - Parameter box: The counter.
/// - Returns: The count after this call.
private func bump(_ box: LockedBox<Int>) -> Int {
    var count: Int = 0
    box.update { stored in
        stored += 1
        count = stored
    }
    return count
}

/// Lets waiting callers through once it is opened.
private actor Gate {
    /// Whether the gate is open.
    private var isOpen: Bool = false
    /// The callers waiting.
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Wait until the gate is open.
    func wait() async {
        if isOpen {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiting.append(continuation)
        }
    }

    /// Open the gate and let every waiting caller through.
    func open() {
        isOpen = true
        for continuation in waiting {
            continuation.resume()
        }
        waiting = []
    }
}
