import AppKit
import RimuCore
import WebKit
import XCTest

@testable import RimuUI

/// The page takes the colour of the surface it is drawn on (`PageBackground`):
/// the pixels of real message web views are compared with the theme's sRGB
/// colours, or with a plain page that has the expected colour.
@MainActor
final class PageBackgroundTests: XCTestCase {
    /// How a page is shown.
    private struct Setting {
        /// The theme.
        var theme: Theme = BuiltInThemes.solarized
        /// The window's appearance.
        var appearance: NSAppearance.Name = .darkAqua
        /// The surface.
        var surface: PageSurface = .pane
        /// Whether the page is pinned to the light scheme (the paper card).
        var lightScheme: Bool = false
        /// The colour a light-only mail is darkened onto.
        var darkenedPane: ThemeColor?
    }

    /// The core's document head, read once.
    private static var cachedHead: String?

    /// Wrap mail in the core's document.
    ///
    /// - Parameter body: The body's HTML, with any style element of the mail.
    /// - Returns: The document.
    private func document(_ body: String) throws -> String {
        if Self.cachedHead == nil {
            let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-page-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let preview: String = try RimuMailService.open(dataDirectory: directory, semantic: false).previewMarkdown(markdown: "x")
            let end: Range<String.Index> = try XCTUnwrap(preview.range(of: "</head>"))
            Self.cachedHead = String(preview[..<end.upperBound])
        }
        return try XCTUnwrap(Self.cachedHead) + "\n<body>\n\(body)\n</body>\n</html>\n"
    }

    /// Show a document the way the reading pane does and read two pixels: one
    /// in the page's margin and one far below its content.
    ///
    /// - Parameters:
    ///   - document: The document.
    ///   - setting: How it is shown.
    /// - Returns: The colours, as `r,g,b,a` in 0...255.
    private func pixels(of document: String, _ setting: Setting) async throws -> [String] {
        let window: NSWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: setting.appearance)
        defer { window.close() }
        let pool: MessageWebViewPool = MessageWebViewPool(
            capacity: 0, refillDelay: nil,
            makeKit: { MessageWebViewKit(navigationGuard: NavigationGuard(openExternally: { _ in })) })
        let measured: XCTestExpectation = expectation(description: "measured")
        measured.assertForOverFulfill = false
        weak var shown: MessageWebView.FittingWebView?
        let view: MessageWebView = MessageWebView(
            document: document, messageID: 1, loader: { _, _ in nil },
            onContentHeight: { height in
                if height <= BodyLayout.collapsedHeight {
                    XCTAssertEqual(shown?.alphaValue, 0, "nothing shows before the page has its colours")
                    shown?.setFrameSize(NSSize(width: 300, height: MessageWebView.Coordinator.collapsedHeight))
                } else {
                    measured.fulfill()
                }
            },
            lightScheme: setting.lightScheme, surface: setting.surface, darkenedPane: setting.darkenedPane,
            theme: setting.theme, pool: pool)
        let coordinator: MessageWebView.Coordinator = view.makeCoordinator()
        let webView: MessageWebView.FittingWebView = view.makeWebView(coordinator: coordinator)
        shown = webView
        webView.setFrameSize(NSSize(width: 300, height: 200))
        window.contentView?.addSubview(webView)
        view.update(webView, coordinator: coordinator)
        await fulfillment(of: [measured], timeout: 15)
        XCTAssertEqual(webView.alphaValue, 1)
        webView.setFrameSize(NSSize(width: 300, height: 200))
        let image: NSImage = try await webView.takeSnapshot(configuration: nil)
        MessageWebView.dismantleNSView(webView, coordinator: coordinator)
        return try [(2, 2), (150, 196)].map { x, y in try Self.pixel(of: image, x: x, y: y) }
    }

    /// One pixel of a 300 by 200 point picture, in sRGB.
    ///
    /// - Parameters:
    ///   - image: The picture.
    ///   - x: Points from the left.
    ///   - y: Points from the top.
    /// - Returns: `r,g,b,a` in 0...255.
    private static func pixel(of image: NSImage, x: CGFloat, y: CGFloat) throws -> String {
        let picture: CGImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let context: CGContext = try XCTUnwrap(
            CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(picture, in: CGRect(x: -x, y: y - 199, width: 300, height: 200))
        let bytes: UnsafeMutablePointer<UInt8> = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { String(bytes[$0]) }.joined(separator: ",")
    }

    /// The pixels of a page that is one opaque colour all over.
    ///
    /// - Parameter color: The colour, in CSS.
    /// - Returns: What `pixels` gives for it.
    private func plain(_ color: String) async throws -> [String] {
        try await pixels(of: try document("<style>html{background:\(color)}</style>x"), Setting())
    }

    /// Un-styled mail has its surface's colour in every built-in theme, light and dark.
    func testUnstyledMailTakesTheSurfaceColour() async throws {
        let mail: String = try document("<p>Hello</p>")
        for theme: Theme in BuiltInThemes.all {
            for (appearance, set) in [(NSAppearance.Name.aqua, theme.light), (.darkAqua, theme.dark)] {
                for surface: PageSurface in PageSurface.allCases {
                    let shown: [String] = try await pixels(
                        of: mail,
                        Setting(theme: theme, appearance: appearance, surface: surface, lightScheme: surface == .paper))
                    let color: ThemeColor = surface.color(in: set)
                    let expected: [String] = Array(repeating: "\(color.red),\(color.green),\(color.blue),255", count: 2)
                    XCTAssertEqual(shown, expected, "\(theme.name) \(appearance.rawValue) \(surface)")
                }
            }
        }
    }

    /// The view behind the page has the page's colour too, in the appearance
    /// it is shown in, until the web view goes back to the pool.
    func testViewBehindThePageHasThePageColour() throws {
        let kit: MessageWebViewKit = MessageWebViewKit(navigationGuard: NavigationGuard(openExternally: { _ in }))
        defer { kit.retire() }
        let theme: Theme = BuiltInThemes.solarized
        kit.webView.wantsLayer = true
        kit.webView.pageColor = PageColor(light: theme.light[.bgSurface], dark: theme.dark[.bgSurface])
        for (name, set) in [(NSAppearance.Name.aqua, theme.light), (.darkAqua, theme.dark)] {
            kit.webView.appearance = NSAppearance(named: name)
            kit.webView.updateLayer()
            let color: [CGFloat] = try XCTUnwrap(kit.webView.layer?.backgroundColor?.components)
            let expected: ThemeColor = set[.bgSurface]
            XCTAssertEqual(color.map { Int(($0 * 255).rounded()) }, [Int(expected.red), Int(expected.green), Int(expected.blue), 255])
        }
        kit.detach()
        XCTAssertNil(kit.webView.pageColor)
    }

    /// A mail's own opaque background fills the view, set on the body or on the root.
    func testMailKeepsItsOwnBackground() async throws {
        let expected: [String] = try await plain("#ffeecc")
        for rule: String in ["body{background:#ffeecc}", "html{background:#ffeecc}", "body{background:linear-gradient(#ffeecc,#ffeecc)}"] {
            let shown: [String] = try await pixels(of: try document("<style>\(rule)</style><p>Hello</p>"), Setting())
            XCTAssertEqual(shown, expected, rule)
        }
    }

    /// A background the mail makes transparent shows the surface, and a translucent one tints it.
    func testTransparentAndTranslucentBackgrounds() async throws {
        let surface: ThemeColor = BodyPaper.paneColor(in: BuiltInThemes.solarized.dark)
        let clear: [String] = try await pixels(
            of: try document("<style>body{background:transparent !important}</style><p>Hello</p>"), Setting())
        let clearExpected: [String] = try await plain(surface.css)
        XCTAssertEqual(clear, clearExpected)
        let tinted: [String] = try await pixels(
            of: try document("<style>body{background:rgba(255,0,0,0.5)}</style><p>Hello</p>"), Setting())
        let tintedExpected: [String] = try await plain("linear-gradient(rgba(255,0,0,0.5),rgba(255,0,0,0.5)),\(surface.css)")
        XCTAssertEqual(tinted, tintedExpected)
    }

    /// A light-only mail that is darkened ends on the pane's colour, whether
    /// it leaves its page unpainted or paints it white.
    func testDarkenedMailTakesThePaneColour() async throws {
        let pane: ThemeColor = BodyPaper.paneColor(in: BuiltInThemes.arctic.dark)
        let expected: [String] = try await plain(pane.css)
        for style: String in ["", "<style>body{background:transparent}</style>", "<style>html{background:#fff}</style>"] {
            let shown: [String] = try await pixels(
                of: try document("\(style)<p style=\"color:#333\">Hello</p>"),
                Setting(theme: BuiltInThemes.arctic, darkenedPane: pane))
            XCTAssertEqual(shown, expected, style)
        }
    }

    /// Compare pixels, which may differ by the rounding of a gradient.
    ///
    /// - Parameters:
    ///   - shown: The pixels of the mail.
    ///   - expected: The pixels it should have.
    ///   - message: What was compared.
    private func assertClose(_ shown: [String], _ expected: [String], _ message: String) {
        let values: ([String]) -> [Int] = { pixels in pixels.flatMap { $0.split(separator: ",").compactMap { Int($0) } } }
        let isClose: Bool = zip(values(shown), values(expected)).allSatisfy { abs($0 - $1) <= 2 }
        XCTAssertTrue(isClose, "\(shown) is not \(expected): \(message)")
    }

    /// A darkened mail keeps the colour of its root, on which its text was mapped.
    func testDarkenedMailKeepsTheColourOfItsRoot() async throws {
        let pane: ThemeColor = BodyPaper.paneColor(in: BuiltInThemes.arctic.dark)
        let expected: [String] = try await plain("#ffd400")
        for style: String in ["html{background:#ffd400}", "html{background:#ffd400}body{width:50px;height:20px;margin:40px;background:#fff}"] {
            let shown: [String] = try await pixels(
                of: try document("<style>\(style)</style><p>Hello</p>"), Setting(theme: BuiltInThemes.arctic, darkenedPane: pane))
            XCTAssertEqual(shown, expected, style)
        }
    }

    /// A darkened mail whose light page is given in another form of a colour is dark as well.
    func testDarkenedMailInEveryFormOfWhite() async throws {
        let pane: ThemeColor = BodyPaper.paneColor(in: BuiltInThemes.arctic.dark)
        let expected: [String] = try await plain(pane.css)
        for color: String in ["color(srgb 1 1 1)", "color(display-p3 1 1 1)", "lab(100 0 0)", "lch(100 0 0)", "oklab(1 0 0)", "oklch(1 0 0)"] {
            let shown: [String] = try await pixels(
                of: try document("<style>body{background:\(color)}</style><p>Hello</p>"),
                Setting(theme: BuiltInThemes.arctic, darkenedPane: pane))
            assertClose(shown, expected, color)
        }
    }
}
