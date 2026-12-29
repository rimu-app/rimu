import AppKit
import RimuCore
import WebKit
import XCTest

@testable import RimuUI

/// Light-only HTML mail in a dark appearance: `DarkenScript` remaps its
/// colours after the load and before the body is measured, keeps what the
/// mail meant to keep, and changes nothing about page JavaScript or the CSP.
///
/// The documents are the core's real wrapper (its stylesheet and
/// Content-Security-Policy, from a core in a temporary data directory, never
/// the user's) around a test body, loaded through the message web view's own
/// coordinator. Computed styles are read with `evaluateJavaScript`, which is
/// app-injected script; page scripts stay off.
@MainActor
final class DarkenWebTests: XCTestCase {
    /// Arctic's dark bg/surface: the pane the test bodies are darkened onto.
    private let pane: ThemeColor = BodyPaper.paneColor(in: BuiltInThemes.arctic.dark)

    /// A message web view in a window of its own, with its coordinator.
    private struct Stage {
        /// Keeps the web view in a window with a known appearance.
        let window: NSWindow
        /// The web view.
        let webView: MessageWebView.FittingWebView
        /// Loads documents the way the app does.
        let coordinator: MessageWebView.Coordinator
    }

    /// Wrap a body in the core's document: its head (CSP, base stylesheet) and a bare `<body>`.
    ///
    /// - Parameter body: The body's HTML.
    /// - Returns: The document, as the core writes one for HTML mail with its own colours.
    private func document(body: String) throws -> String {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-darken-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let preview: String = service.previewMarkdown(markdown: "x")
        let head: Range<String.Index> = try XCTUnwrap(preview.range(of: "</head>"))
        XCTAssertTrue(preview.contains("Content-Security-Policy"), "the core's head carries the policy")
        return preview[..<head.upperBound] + "\n<body>\n\(body)\n</body>\n</html>\n"
    }

    /// Show a document the way the reading pane does and wait until its
    /// height has been measured (the moment the app reveals the body).
    ///
    /// - Parameters:
    ///   - document: The document.
    ///   - appearance: The window's appearance.
    ///   - darkenedPane: The pane colour to darken onto; `nil` shows the document as it is.
    ///   - loader: Serves `rimu-cid:` images.
    ///   - lifter: Lifts dark pictures; by default one of its own that fetches nothing.
    /// - Returns: The stage, with the document loaded and measured.
    private func show(
        _ document: String, appearance: NSAppearance.Name, darkenedPane: ThemeColor?,
        loader: @escaping CIDSchemeHandler.Loader = { _, _ in nil },
        lifter: ImageLifter = ImageLifter(fetch: { _ in nil })
    ) async throws -> Stage {
        let window: NSWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.borderless], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let schemeHandler: CIDSchemeHandler = CIDSchemeHandler(loader: loader)
        let webView: MessageWebView.FittingWebView = MessageWebView.FittingWebView(
            frame: CGRect(x: 0, y: 0, width: 600, height: 300),
            configuration: MessageWebViewConfiguration.make(schemeHandler: schemeHandler))
        let container: NSView = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 300))
        container.addSubview(webView)
        window.contentView = container
        let coordinator: MessageWebView.Coordinator = MessageWebView.Coordinator(
            schemeHandler: schemeHandler, navigationGuard: NavigationGuard(openExternally: { _ in }), imageMenu: ImageMenuController())
        webView.navigationDelegate = coordinator.navigationGuard
        coordinator.attach(webView)
        coordinator.imageLifter = lifter

        let measured: XCTestExpectation = expectation(description: "measured")
        measured.assertForOverFulfill = false
        coordinator.onContentHeight = { [weak webView] height in
            if height <= BodyLayout.collapsedHeight {
                // What the layout does while the body is measured.
                webView?.setFrameSize(NSSize(width: 600, height: MessageWebView.Coordinator.collapsedHeight))
            } else {
                measured.fulfill()
            }
        }
        coordinator.load(document: document, messageID: 1, darkenedPane: darkenedPane, into: webView)
        await fulfillment(of: [measured], timeout: 15)
        return Stage(window: window, webView: webView, coordinator: coordinator)
    }

    /// Evaluate an expression in the page's own world and return its string value.
    ///
    /// - Parameters:
    ///   - expression: A JavaScript expression that yields a string.
    ///   - webView: The web view.
    /// - Returns: The string.
    private func string(_ expression: String, in webView: WKWebView) async throws -> String {
        let value: Any? = try await webView.evaluateJavaScript(expression)
        return try XCTUnwrap(value as? String, expression)
    }

    /// One computed style property of the first element matching a selector.
    ///
    /// - Parameters:
    ///   - property: The property, as `getComputedStyle` names it (`backgroundColor`).
    ///   - selector: A CSS selector.
    ///   - webView: The web view.
    /// - Returns: The computed value.
    private func style(_ property: String, of selector: String, in webView: WKWebView) async throws -> String {
        try await string("getComputedStyle(document.querySelector('\(selector)')).\(property)", in: webView)
    }

    /// The red, green and blue of a computed colour.
    ///
    /// - Parameter color: `rgb(r, g, b)` or `rgba(r, g, b, a)`.
    /// - Returns: The three channels, 0...255.
    private func channels(_ color: String) throws -> [Double] {
        let numbers: [Double] = color.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
        XCTAssertGreaterThanOrEqual(numbers.count, 3, color)
        return Array(numbers.prefix(3))
    }

    /// How bright a computed colour is.
    ///
    /// - Parameter color: The computed colour.
    /// - Returns: The mean of its channels, 0 (black) to 1 (white).
    private func brightness(_ color: String) throws -> Double {
        try channels(color).reduce(0, +) / (3 * 255)
    }

    /// The contrast ratio of two computed colours (WCAG).
    ///
    /// - Parameters:
    ///   - first: One computed colour.
    ///   - second: The other.
    /// - Returns: The ratio, 1 (same) to 21 (black on white).
    private func contrast(_ first: String, _ second: String) throws -> Double {
        /// The relative luminance of a computed colour.
        func luminance(_ color: String) throws -> Double {
            let linear: [Double] = try channels(color).map { value in
                let unit: Double = value / 255
                return unit <= 0.04045 ? unit / 12.92 : pow((unit + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let one: Double = try luminance(first)
        let two: Double = try luminance(second)
        return (max(one, two) + 0.05) / (min(one, two) + 0.05)
    }

    /// Pale tinted boxes on a white card stay visible as boxes in their own
    /// hue, their text stays readable, and white is still exactly the pane.
    func testPaleTintedBoxesStayVisibleInTheirHue() async throws {
        let body: String = """
            <table width="100%" bgcolor="#f6f9fc"><tr><td style="padding:24px"><table id="card" width="520" bgcolor="#ffffff"><tr><td>
            <p id="green" style="background:#e8f5e9;color:#1b5e20">Payment successful.</p>
            <p id="yellow" style="background:#fff8e1;color:#6d4c00">Your card expires next month.</p>
            <p id="blue" style="background:#e3f2fd;color:#0d47a1">Tip</p>
            <p id="grey" style="background:#f4f4f4;color:#333333">Note</p>
            </td></tr></table></td></tr></table>
            """
        let stage: Stage = try await show(try document(body: body), appearance: .darkAqua, darkenedPane: pane)
        defer { stage.window.close() }

        let card: String = try await style("backgroundColor", of: "#card", in: stage.webView)
        XCTAssertEqual(try channels(card), [Double(pane.red), Double(pane.green), Double(pane.blue)], "white is the pane's colour")
        for name: String in ["green", "yellow", "blue"] {
            let fill: String = try await style("backgroundColor", of: "#\(name)", in: stage.webView)
            let rgb: [Double] = try channels(fill)
            XCTAssertGreaterThan(try contrast(fill, card), 1.25, "\(name) stands out from the card: \(fill) on \(card)")
            XCTAssertLessThan(try brightness(fill), 0.35, "\(name) is dark: \(fill)")
            switch name {
            case "green":
                XCTAssertGreaterThan(rgb[1], rgb[0] + 12, "still green: \(fill)")
                XCTAssertGreaterThan(rgb[1], rgb[2] + 12, "still green: \(fill)")
            case "yellow":
                XCTAssertGreaterThan(rgb[0], rgb[2] + 20, "still yellow: \(fill)")
                XCTAssertGreaterThan(rgb[1], rgb[2] + 12, "still yellow: \(fill)")
            default:
                XCTAssertGreaterThan(rgb[2], rgb[0] + 20, "still blue: \(fill)")
            }
            let text: String = try await style("color", of: "#\(name)", in: stage.webView)
            XCTAssertGreaterThanOrEqual(try contrast(text, fill), 4.5, "\(name) text is readable: \(text) on \(fill)")
        }
        let grey: [Double] = try channels(try await style("backgroundColor", of: "#grey", in: stage.webView))
        XCTAssertLessThan(abs((grey[2] - grey[0]) - Double(pane.blue - pane.red)), 6, "a neutral grey keeps the pane's tint: \(grey)")
        let panel: String = try await style("backgroundColor", of: "#grey", in: stage.webView)
        XCTAssertGreaterThan(try contrast(panel, card), 1.07, "a light grey panel is still a panel on the card: \(panel) on \(card)")
        XCTAssertLessThan(try brightness(panel), 0.3, "and is dark: \(panel)")
    }

    /// A mail with a partial dark stylesheet (it swaps the logo and recolours
    /// links and buttons in dark mode, but keeps its white page and dark text)
    /// is light-only for the core, so it is darkened and its text is readable.
    func testMailWithAPartialDarkStylesheetIsDarkened() async throws {
        let html: String = """
            <html><head><style>.body{color:#333333}
            @media (prefers-color-scheme: dark) { .dark-img { display:block !important } .light-img { display:none !important }
            .link { color:#ffffff !important } .primary { background-color:#db0011 !important } }</style></head>
            <body><table width="100%" bgcolor="#FFFFFF"><tr><td class="body" id="text">Dear customer, there is still time.
            <a class="link" id="link" href="https://example.org/">Terms</a></td></tr>
            <tr><td id="hero" bgcolor="#F3F3F3" style="color:#333333">A headline</td></tr></table></body></html>
            """
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-darken-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let rendered: QuotedDocument = try service.renderQuoted(html: html, forwardOf: nil)
        XCTAssertTrue(rendered.needsLightPaper, "a dark rule without a dark background is not dark support")
        let dark: ColorSet = BuiltInThemes.arctic.dark
        XCTAssertEqual(BodyPaper.treatment(activeSet: dark, needsLightPaper: rendered.needsLightPaper, darkening: true), .darkened)
        XCTAssertTrue(BodyPaper.offersOriginal(activeSet: dark, needsLightPaper: rendered.needsLightPaper, setting: true))

        let stage: Stage = try await show(rendered.document, appearance: .darkAqua, darkenedPane: pane)
        defer { stage.window.close() }
        let page: String = "rgb(\(pane.red), \(pane.green), \(pane.blue))"
        let text: String = try await style("color", of: "#text", in: stage.webView)
        XCTAssertGreaterThanOrEqual(try contrast(text, page), 4.5, "body text is readable on the pane: \(text)")
        let hero: String = try await style("backgroundColor", of: "#hero", in: stage.webView)
        XCTAssertLessThan(try brightness(hero), 0.3, "the light grey panel is dark: \(hero)")
        let heroText: String = try await style("color", of: "#hero", in: stage.webView)
        XCTAssertGreaterThanOrEqual(try contrast(heroText, hero), 4.5, "and its text is readable: \(heroText)")
        let link: String = try await style("color", of: "#link", in: stage.webView)
        XCTAssertGreaterThanOrEqual(try contrast(link, page), 4.5, "the link is readable: \(link)")
    }

    /// A mail's own colour transition does not delay the overrides: the new
    /// colour is there at once, not faded in from the light one.
    func testOverridesAreNotSlowedByTheMailsTransitions() async throws {
        let body: String = """
            <style>a, p { transition: background-color 5s ease, color 5s ease; }</style>
            <table width="100%" bgcolor="#ffffff"><tr><td><p id="text" style="color:#212121">Name</p>
            <a id="link" style="color:#0015AF">site</a></td></tr></table>
            """
        let stage: Stage = try await show(try document(body: body), appearance: .darkAqua, darkenedPane: pane)
        defer { stage.window.close() }
        let page: String = "rgb(\(pane.red), \(pane.green), \(pane.blue))"
        for selector: String in ["#text", "#link"] {
            let color: String = try await style("color", of: selector, in: stage.webView)
            XCTAssertGreaterThanOrEqual(try contrast(color, page), 4.5, "\(selector) is light at once: \(color)")
        }
    }

    /// A white mail with dark text is dark with light text by the time it is
    /// measured; its white is the pane's colour and the root is transparent.
    func testWhiteMailEndsDarkWithLightText() async throws {
        let body: String = """
            <table id="page" width="100%" bgcolor="#ffffff"><tr><td id="cell" style="background:#f6f9fc;border:1px solid #e6ebf1">
            <p id="text" style="color:#333333">Receipt from Acme</p><a id="link" href="https://example.org/" style="color:#0b57d0">site</a>
            </td></tr></table>
            """
        let stage: Stage = try await show(try document(body: body), appearance: .darkAqua, darkenedPane: pane)
        defer { stage.window.close() }

        let page: [Double] = try channels(try await style("backgroundColor", of: "#page", in: stage.webView))
        XCTAssertEqual(page[0], Double(pane.red), accuracy: 1, "white becomes the pane's colour")
        XCTAssertEqual(page[1], Double(pane.green), accuracy: 1)
        XCTAssertEqual(page[2], Double(pane.blue), accuracy: 1)
        let cell: String = try await style("backgroundColor", of: "#cell", in: stage.webView)
        XCTAssertLessThan(try brightness(cell), 0.3, "a pale panel is dark: \(cell)")
        XCTAssertGreaterThan(try brightness(cell), try brightness("rgb(\(pane.red), \(pane.green), \(pane.blue))"), "and stands above the pane")
        let text: String = try await style("color", of: "#text", in: stage.webView)
        XCTAssertGreaterThan(try brightness(text), 0.7, "dark text is light: \(text)")
        let link: [Double] = try channels(try await style("color", of: "#link", in: stage.webView))
        XCTAssertGreaterThan(link[2], link[0], "a blue link stays blue: \(link)")
        XCTAssertGreaterThan(link[2], 200, "and is lifted for contrast: \(link)")
        let border: String = try await style("borderTopColor", of: "#cell", in: stage.webView)
        XCTAssertLessThan(try brightness(border), 0.4, "a light line is dark: \(border)")
        let root: String = try await style("backgroundColor", of: "html", in: stage.webView)
        XCTAssertTrue(root == "rgba(0, 0, 0, 0)" || root == "transparent", root)
        let scheme: String = try await style("colorScheme", of: "html", in: stage.webView)
        XCTAssertEqual(scheme, "dark")
    }

    /// A saturated button keeps its fill and its text; text on a fill that is
    /// kept does not take the flipped colour of the text around it.
    func testSaturatedButtonAndKeptFillsKeepTheirColours() async throws {
        let body: String = """
            <div style="background:#ffffff;color:#222222">Order <a id="button" href="https://example.org/" \
            style="background:#635bff;color:#ffffff;padding:10px">View invoice</a>
            <span id="sale" style="background:#ffd400">Sale</span>
            <div id="banner" style="background:#ffd400"><b id="unset">Ends today</b></div></div>
            """
        let stage: Stage = try await show(try document(body: body), appearance: .darkAqua, darkenedPane: pane)
        defer { stage.window.close() }

        let button: String = try await style("backgroundColor", of: "#button", in: stage.webView)
        XCTAssertEqual(button, "rgb(99, 91, 255)")
        let buttonText: String = try await style("color", of: "#button", in: stage.webView)
        XCTAssertEqual(buttonText, "rgb(255, 255, 255)")
        let sale: String = try await style("backgroundColor", of: "#sale", in: stage.webView)
        XCTAssertEqual(sale, "rgb(255, 212, 0)")
        let saleText: String = try await style("color", of: "#sale", in: stage.webView)
        XCTAssertEqual(saleText, "rgb(34, 34, 34)", "inherited dark text stays dark on the kept yellow")
        let unset: String = try await style("color", of: "#unset", in: stage.webView)
        XCTAssertEqual(unset, "rgb(34, 34, 34)", "also where the element itself sets no colour")
    }

    /// Text with no colour of its own is read under the light scheme the mail
    /// was written for: black on a kept fill, light on the darkened page.
    func testDefaultTextIsReadUnderTheLightScheme() async throws {
        let body: String = """
            <div id="page" style="background:#ffffff"><p id="plain">Hello</p>
            <div id="banner" style="background:#ffd400">Ends today</div></div>
            """
        let stage: Stage = try await show(try document(body: body), appearance: .darkAqua, darkenedPane: pane)
        defer { stage.window.close() }

        let banner: String = try await style("color", of: "#banner", in: stage.webView)
        XCTAssertEqual(banner, "rgb(0, 0, 0)")
        let plain: String = try await style("color", of: "#plain", in: stage.webView)
        XCTAssertGreaterThan(try brightness(plain), 0.7, plain)
    }

    /// A mail that is dark already keeps every colour.
    func testAlreadyDarkMailIsUnchanged() async throws {
        let body: String = """
            <div id="page" style="background:#111111;color:#eeeeee;padding:20px">Night edition
            <div id="panel" style="background:#222a35;color:#c8d2dc;border:1px solid #3a4452">Story</div>
            <a id="button" href="https://example.org/" style="background:#e5484d;color:#ffffff">Read</a></div>
            """
        let document: String = try document(body: body)
        let before: Stage = try await show(document, appearance: .aqua, darkenedPane: nil)
        defer { before.window.close() }
        let after: Stage = try await show(document, appearance: .darkAqua, darkenedPane: pane)
        defer { after.window.close() }

        for (selector, property) in [
            ("#page", "backgroundColor"), ("#page", "color"), ("#panel", "backgroundColor"), ("#panel", "color"),
            ("#panel", "borderTopColor"), ("#button", "backgroundColor"), ("#button", "color"),
        ] {
            let written: String = try await style(property, of: selector, in: before.webView)
            let shown: String = try await style(property, of: selector, in: after.webView)
            XCTAssertEqual(shown, written, "\(selector) \(property)")
        }
    }

    /// The light appearance never darkens: the decision says so, and a body
    /// shown without a pane colour keeps its white page and dark text.
    func testNothingRunsInLightAppearance() async throws {
        for needsLightPaper: Bool in [false, true] {
            for darkening: Bool in [false, true] {
                XCTAssertEqual(
                    BodyPaper.treatment(
                        activeSet: BuiltInThemes.arctic.light, needsLightPaper: needsLightPaper, darkening: darkening),
                    .asIs)
            }
        }
        let body: String = "<div id=\"page\" style=\"background:#ffffff;color:#333333\">Receipt</div>"
        let stage: Stage = try await show(try document(body: body), appearance: .aqua, darkenedPane: nil)
        defer { stage.window.close() }

        let page: String = try await style("backgroundColor", of: "#page", in: stage.webView)
        XCTAssertEqual(page, "rgb(255, 255, 255)")
        let text: String = try await style("color", of: "#page", in: stage.webView)
        XCTAssertEqual(text, "rgb(51, 51, 51)")
        let inline: String = try await string("document.querySelector('#page').getAttribute('style')", in: stage.webView)
        XCTAssertFalse(inline.contains("important"), "nothing was written: \(inline)")
        let visible: String = try await string("typeof rimuDarken", in: stage.webView, world: DarkenScript.world)
        XCTAssertEqual(visible, "undefined", "the script was never evaluated")
    }

    /// Darkening leaves page JavaScript off, the page's world empty and the CSP as the core wrote it.
    func testPageJavaScriptStaysOffAndThePolicyIsUntouched() async throws {
        let body: String = """
            <script>document.title = "ran"; window.pageRan = true;</script>
            <div id="page" style="background:#ffffff;color:#333333" onclick="window.pageRan = true">Receipt</div>
            """
        let document: String = try document(body: body)
        let stage: Stage = try await show(document, appearance: .darkAqua, darkenedPane: pane)
        defer { stage.window.close() }

        XCTAssertFalse(stage.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        let title: String = try await string("document.title", in: stage.webView)
        XCTAssertEqual(title, "", "the page's script did not run")
        let ran: String = try await string("String(window.pageRan)", in: stage.webView)
        XCTAssertEqual(ran, "undefined")
        let leaked: String = try await string("typeof rimuDarken", in: stage.webView)
        XCTAssertEqual(leaked, "undefined", "the page's world does not see the app's script")
        let own: String = try await string("typeof rimuDarken", in: stage.webView, world: DarkenScript.world)
        XCTAssertEqual(own, "function", "it lives in its own world")
        let policy: String = try await string(
            "document.querySelector('meta[http-equiv=\"Content-Security-Policy\"]').content", in: stage.webView)
        XCTAssertEqual(policy, "default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid:")
        let page: String = try await style("backgroundColor", of: "#page", in: stage.webView)
        XCTAssertLessThan(try brightness(page), 0.3, "and the mail was darkened all the same: \(page)")
    }

    /// The app's own elements follow the theme and are left alone; a search
    /// match still gets the flipped text colour of the text it sits in.
    func testPlaceholdersAndSearchMatchesAreLeftAlone() async throws {
        let body: String = """
            <div style="background:#ffffff;color:#333333"><p id="only"><mark class="rimu-match">receipt</mark></p>
            <span class="rimu-blocked" id="blocked"><div><span id="label">Image</span></div></span></div>
            """
        let stage: Stage = try await show(try document(body: body), appearance: .darkAqua, darkenedPane: pane)
        defer { stage.window.close() }

        let match: String = try await style("color", of: "mark", in: stage.webView)
        XCTAssertGreaterThan(try brightness(match), 0.7, "the match's text is light: \(match)")
        let matchFill: String = try await style("backgroundColor", of: "mark", in: stage.webView)
        XCTAssertEqual(matchFill, "rgb(30, 74, 66)", "the dark appearance's highlight, untouched")
        for id in ["blocked", "label"] {
            let inline: String = try await string("String(document.getElementById('\(id)').getAttribute('style'))", in: stage.webView)
            XCTAssertEqual(inline, "null", "nothing is written on the placeholder (\(id))")
        }
    }

    /// The summary the script returns is read.
    func testSummaryCountsWhatChanged() async throws {
        let body: String = "<div id=\"page\" style=\"background:#ffffff;color:#333333;border:1px solid #dddddd\">Receipt</div>"
        let stage: Stage = try await show(try document(body: body), appearance: .darkAqua, darkenedPane: nil)
        defer { stage.window.close() }

        let result: DarkenScript.Summary? = await DarkenScript.run(in: stage.webView, pane: pane)
        let first: DarkenScript.Summary = try XCTUnwrap(result)
        XCTAssertEqual(first.backgrounds, 1)
        XCTAssertEqual(first.texts, 1)
        XCTAssertEqual(first.borders, 4)
        XCTAssertEqual(first.images, 0)
        XCTAssertEqual(first.candidates, [])
        XCTAssertEqual(DarkenScript.call(pane: ThemeColor(rgba: 0x0F17_20FF)), "rimuDarken({pane:[15,23,32]})")
        XCTAssertNil(DarkenScript.Summary(value: "no"))
    }

    /// The script lifts a `data:` picture itself; a `rimu-cid:` one taints
    /// the canvas, so the script leaves it and names it as a candidate for
    /// the app. A `.jpg` address and a picture drawn smaller than 24 px are
    /// no candidates.
    func testScriptLiftsDataPicturesAndNamesTheOthers() async throws {
        let png: Data = try Self.darkLogo()
        let body: String = """
            <div style="background:#ffffff"><img id="inline" src="rimu-cid:logo" width="40" height="40">
            <img id="photo" src="rimu-cid:photo.JPG" width="40" height="40">
            <img id="tiny" src="rimu-cid:tiny" width="16" height="16">
            <img id="data" src="data:image/png;base64,\(png.base64EncodedString())" width="40" height="40"></div>
            """
        let stage: Stage = try await show(
            try document(body: body), appearance: .darkAqua, darkenedPane: nil,
            loader: { _, _ in InlineImage(mime: "image/png", data: png) })
        defer { stage.window.close() }
        let loaded: String = try await string("String(document.getElementById('inline').naturalWidth)", in: stage.webView)
        XCTAssertEqual(loaded, "40", "the rimu-cid picture loaded")

        let result: DarkenScript.Summary? = await DarkenScript.run(in: stage.webView, pane: pane)
        let summary: DarkenScript.Summary = try XCTUnwrap(result)
        XCTAssertEqual(summary.images, 1)
        XCTAssertEqual(summary.candidates, [DarkenScript.Candidate(index: 0, source: "rimu-cid:logo")])
        let inline: String = try await string("document.getElementById('inline').getAttribute('src')", in: stage.webView)
        XCTAssertEqual(inline, "rimu-cid:logo", "the script itself cannot read it")
        let data: String = try await string("document.getElementById('data').getAttribute('src')", in: stage.webView)
        XCTAssertTrue(data.hasPrefix("data:image/png;base64,"))
        XCTAssertNotEqual(data, "data:image/png;base64,\(png.base64EncodedString())", "the data picture was redrawn")

        let refused: Bool = await DarkenScript.setLifted(index: 0, dataURL: "https://example.org/x.png", in: stage.webView)
        XCTAssertFalse(refused, "only a PNG data URL is put in")
        let missing: Bool = await DarkenScript.setLifted(index: 7, dataURL: "data:image/png;base64,AAAA", in: stage.webView)
        XCTAssertFalse(missing, "no such candidate")
    }

    /// A transparent dark PNG served by `rimu-cid:` in a light-only mail is
    /// replaced by its lifted version (an inline PNG of the same size, at
    /// the density its `srcset` gave it) after darkening in the dark
    /// appearance, and the body's height stays; in the light appearance it
    /// is untouched.
    func testInlineDarkLogoIsLiftedOnlyWhenDarkened() async throws {
        let png: Data = try Self.darkLogo(size: 80)
        let body: String = """
            <div style="background:#ffffff;color:#333333"><img id="logo" src="rimu-cid:logo" srcset="rimu-cid:logo 2x"> Acme
            <img id="plain" src="rimu-cid:logo"></div>
            """
        let document: String = try document(body: body)
        let loader: CIDSchemeHandler.Loader = { _, _ in InlineImage(mime: "image/png", data: png) }

        let dark: Stage = try await show(document, appearance: .darkAqua, darkenedPane: pane, loader: loader)
        defer { dark.window.close() }
        let heightBefore: String = try await string("String(document.documentElement.scrollHeight)", in: dark.webView)
        var source: String = ""
        for _ in 0..<100 {
            source = try await string("document.getElementById('logo').getAttribute('src')", in: dark.webView)
            if source != "rimu-cid:logo" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(source.hasPrefix("data:image/png;base64,"), String(source.prefix(40)))
        let lifted: Data = try XCTUnwrap(Data(base64Encoded: String(source.dropFirst("data:image/png;base64,".count))))
        XCTAssertGreaterThan(try LiftFixtures.pixel(of: lifted, x: 40, y: 40)[0], 220, "the black disc is light")
        var plain: String = ""
        for _ in 0..<100 {
            plain = try await string("document.getElementById('plain').getAttribute('src')", in: dark.webView)
            let ready: String = try await string(
                "String(document.getElementById('logo').complete && document.getElementById('plain').complete)", in: dark.webView)
            if plain != "rimu-cid:logo", ready == "true" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(plain, source, "the same picture without a srcset gets the same replacement")
        // Only a Retina screen picks the picture of the srcset; any other shows the one of `src` and keeps that.
        let isRetina: Bool = try await string("String(window.devicePixelRatio)", in: dark.webView) == "2"
        let srcset: String = try await string("String(document.getElementById('logo').getAttribute('srcset'))", in: dark.webView)
        if isRetina {
            XCTAssertTrue(srcset.hasPrefix("data:image/png;base64,") && srcset.hasSuffix(" 2x"), "the 2x density is kept")
        } else {
            XCTAssertEqual(srcset, "null")
        }
        let plainSrcset: String = try await string("String(document.getElementById('plain').getAttribute('srcset'))", in: dark.webView)
        XCTAssertEqual(plainSrcset, "null")
        let size: String = try await string(
            "document.getElementById('logo').naturalWidth + 'x' + document.getElementById('plain').naturalWidth", in: dark.webView)
        XCTAssertEqual(size, isRetina ? "40x80" : "80x80", "each is drawn at the size it had")
        let heightAfter: String = try await string("String(document.documentElement.scrollHeight)", in: dark.webView)
        XCTAssertEqual(heightAfter, heightBefore, "the layout did not move")

        let light: Stage = try await show(document, appearance: .aqua, darkenedPane: nil, loader: loader)
        defer { light.window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let untouched: String = try await string("document.getElementById('logo').getAttribute('src')", in: light.webView)
        XCTAssertEqual(untouched, "rimu-cid:logo")
    }

    /// With remote content blocked, darkening a mail with remote pictures fetches nothing.
    func testNoRemoteFetchWhenRemoteContentIsBlocked() async throws {
        let fetches: CallCounter = CallCounter()
        let lifter: ImageLifter = ImageLifter(fetch: { _ in
            fetches.increment()
            return nil
        })
        let png: Data = try Self.darkLogo()
        let body: String = """
            <div style="background:#ffffff;color:#333333"><img id="remote" src="https://rimu.invalid/logo.png" width="40" height="40">
            <img id="inline" src="rimu-cid:logo" width="40" height="40"> Acme</div>
            """
        let document: String = try document(body: body)
        XCTAssertFalse(ImageLifter.allowsRemoteImages(in: document), "the core's default policy blocks remote images")
        let stage: Stage = try await show(
            document, appearance: .darkAqua, darkenedPane: pane,
            loader: { _, _ in InlineImage(mime: "image/png", data: png) }, lifter: lifter)
        defer { stage.window.close() }
        for _ in 0..<100 {
            let source: String = try await string("document.getElementById('inline').getAttribute('src')", in: stage.webView)
            if source != "rimu-cid:logo" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let inline: String = try await string("document.getElementById('inline').getAttribute('src')", in: stage.webView)
        XCTAssertTrue(inline.hasPrefix("data:image/png;base64,"), "the inline picture was lifted, so lifting ran")
        let remote: String = try await string("document.getElementById('remote').getAttribute('src')", in: stage.webView)
        XCTAssertEqual(remote, "https://rimu.invalid/logo.png")
        XCTAssertEqual(fetches.count, 0)
    }

    /// A transparent PNG with a black disc: a dark logo.
    ///
    /// - Parameter size: The side in pixels.
    /// - Returns: The PNG's bytes.
    private static func darkLogo(size: Int = 40) throws -> Data {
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

    /// Evaluate an expression in a content world and return its string value.
    ///
    /// - Parameters:
    ///   - expression: A JavaScript expression that yields a string.
    ///   - webView: The web view.
    ///   - world: The content world.
    /// - Returns: The string.
    private func string(_ expression: String, in webView: WKWebView, world: WKContentWorld) async throws -> String {
        let value: String? = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            webView.evaluateJavaScript(expression, in: nil, in: world) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: value as? String)
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
        return try XCTUnwrap(value, expression)
    }
}
