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
        /// The appearance the window changes to once the page is shown.
        var switchesTo: NSAppearance.Name?
    }

    /// The ways a tint can show: in light, in dark, and darkened.
    private static let settings: [Setting] = [
        Setting(appearance: .aqua), Setting(),
        Setting(theme: BuiltInThemes.arctic, darkenedPane: BodyPaper.paneColor(in: BuiltInThemes.arctic.dark)),
    ]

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

    /// Show a document the way the reading pane does and read some pixels: by
    /// default one in the page's margin and one far below its content.
    ///
    /// - Parameters:
    ///   - document: The document.
    ///   - setting: How it is shown.
    ///   - points: Where the pixels are, from the top left.
    /// - Returns: The colours, as `r,g,b,a` in 0...255.
    private func pixels(
        of document: String, _ setting: Setting, at points: [CGPoint] = [CGPoint(x: 2, y: 2), CGPoint(x: 150, y: 196)]
    ) async throws -> [String] {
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
        // A slow Mac may need longer than the app waits before it shows an unfinished page.
        coordinator.patience = .seconds(60)
        let webView: MessageWebView.FittingWebView = view.makeWebView(coordinator: coordinator)
        shown = webView
        webView.setFrameSize(NSSize(width: 300, height: 200))
        window.contentView?.addSubview(webView)
        view.update(webView, coordinator: coordinator)
        await fulfillment(of: [measured], timeout: TestPace.limit(15, onGitHub: 60))
        XCTAssertEqual(webView.alphaValue, 1)
        webView.setFrameSize(NSSize(width: 300, height: 200))
        if let appearance = setting.switchesTo {
            window.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(300))
        }
        let image: NSImage = try await webView.takeSnapshot(configuration: nil)
        MessageWebView.dismantleNSView(webView, coordinator: coordinator)
        return try points.map { try Self.pixel(of: image, x: $0.x, y: $0.y) }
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
        assertClose(tinted, tintedExpected, "a tint")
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

    /// Show a mail in every way (`settings`) and compare it with a page that
    /// has an opaque colour where the mail has a translucent one.
    ///
    /// - Parameters:
    ///   - style: The mail's CSS, with `TINT` for its colour.
    ///   - tint: The colour, in CSS.
    private func assertTinted(_ style: String, _ tint: String) async throws {
        let points: [CGPoint] = [(2, 2), (15, 15), (45, 4), (290, 100), (150, 196)].map { CGPoint(x: $0.0, y: $0.1) }
        for setting: Setting in Self.settings {
            let set: ColorSet = setting.appearance == .aqua ? setting.theme.light : setting.theme.dark
            let surface: String = (setting.darkenedPane ?? setting.surface.color(in: set)).css
            let mixed: String = try await plain("linear-gradient(\(tint),\(tint)),\(surface)")[0]
            let opaque: String = "rgba(\(mixed.split(separator: ",").dropLast().joined(separator: ",")),1)"
            let shown: [String] = try await pixels(
                of: try document("<style>\(style.replacing("TINT", with: tint))</style><p>&nbsp;</p>"), setting, at: points)
            let expected: [String] = try await pixels(
                of: try document("<style>\(style.replacing("TINT", with: opaque))</style><p>&nbsp;</p>"), Setting(), at: points)
            assertClose(shown, expected, "\(style) \(tint) \(setting.appearance.rawValue) \(setting.darkenedPane?.css ?? "")")
        }
    }

    /// A translucent colour tints the surface below the mail's pictures too,
    /// and each picture keeps its place, size and way of blending.
    func testATintStaysBelowPictures() async throws {
        let three: String =
            "background-image:linear-gradient(#0a0,#0a0),linear-gradient(#00a,#00a),linear-gradient(#aa0,#aa0);"
            + "background-color:TINT;"
        for style: String in [
            "body{background:linear-gradient(transparent,transparent),TINT}",
            "html{background:linear-gradient(transparent,transparent),TINT}",
            // Shorter lists are repeated from their start.
            "body{\(three)background-size:10px 10px,30px 30px;background-repeat:no-repeat}",
            "body{\(three)background-size:20px 20px;background-repeat:no-repeat,repeat-x,no-repeat;background-position:0 0,0 100%}",
            "body{\(three)background-size:10px 10px,30px 30px;background-origin:content-box,border-box;background-repeat:no-repeat;"
                + "background-clip:border-box,content-box;background-attachment:fixed,scroll}",
            "body{\(three)background-size:20px 20px,40px 40px;background-repeat:no-repeat;background-blend-mode:multiply,screen}",
            "body{background:linear-gradient(#0a0,#0a0) 0 0/20px 20px no-repeat,TINT;-webkit-background-clip:text}",
            // Without a picture, what is said about one does not matter.
            "body{background-color:TINT;background-size:10px 10px;background-repeat:no-repeat;background-position:50% 50%}",
        ] {
            try await assertTinted(style, "rgba(255,0,0,0.5)")
        }
    }

    /// The colour of the root is under the body's, which is then only as large as the body.
    func testATintOfTheRoot() async throws {
        for style: String in [
            "html{background:TINT}", "html{background:TINT}body{background:#0a0}",
            "html{background:TINT}body{background:linear-gradient(#0a0,#0a0) 0 0/20px 20px no-repeat}",
            // Too faint to be seen, though the root has a colour with it.
            "html{background-color:color(srgb 1 0 0 / 0.0001)}body{background:TINT}",
        ] {
            try await assertTinted(style, "rgba(255,0,0,0.5)")
        }
    }

    /// A picture that is to blend with a colour the mail does not have is
    /// shown as it is, and does not blend with the surface.
    func testAPictureDoesNotBlendWithTheSurface() async throws {
        let images: String = "background-image:url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='9' height='9'/%3E,(\"),"
            + "linear-gradient(#0a0,#0a0)"
        let expected: [String] = try await plain("#0a0")
        for setting: Setting in Self.settings {
            for modes: String in ["multiply", "screen,multiply"] {
                let shown: [String] = try await pixels(
                    of: try document("<style>body{\(images);background-blend-mode:\(modes)}</style><p>Hello</p>"), setting)
                assertClose(shown, expected, "\(modes) \(setting.appearance.rawValue)")
            }
        }
    }

    /// A colour with no opacity shows the surface and an opaque one hides it,
    /// in every form CSS has for a colour.
    func testEveryFormOfAColour() async throws {
        let clear: [String] = [
            "rgb(255 0 0 / 0)", "rgba(255,0,0,0%)", "rgb(255 0 0 / none)", "hsl(20 50% 50% / 0)", "hwb(20 20% 20% / none)",
            "color(srgb 1 0 0 / 0)", "color(display-p3 1 0 0 / none)", "color(xyz 0.4 0.2 0.1 / 0%)", "lab(50 40 40 / 0)",
            "lch(50 40 40 / none)", "oklab(0.6 0.1 0.1 / 0%)", "oklch(0.6 0.15 30 / 0)", "oklch(0.6 0.15 30 / none)",
            "color-mix(in oklch,transparent,transparent)",
        ]
        let green: [String] = [
            "rgb(0 128 0 / 100%)", "hsl(120 100% 25.1%)", "color(srgb 0 0.50196 0)", "color(srgb 0 0.50196 0 / 1)",
            "lab(46.278 -47.552 48.586)", "lch(46.278 67.984 134.384 / 1)", "oklab(0.51975 -0.1403 0.10768)",
            "oklch(0.51975 0.17686 142.495 / 100%)",
        ]
        let hidden: [String] = try await plain("rgb(0,128,0)")
        for setting: Setting in Self.settings {
            let set: ColorSet = setting.appearance == .aqua ? setting.theme.light : setting.theme.dark
            let surface: [String] = try await plain((setting.darkenedPane ?? setting.surface.color(in: set)).css)
            for (colors, expected) in [(clear, surface), (green, hidden)] {
                for color: String in colors {
                    let shown: [String] = try await pixels(
                        of: try document("<style>html,body{background-color:\(color)}</style><p>Hello</p>"), setting)
                    assertClose(shown, expected, "\(color) \(setting.appearance.rawValue)")
                }
            }
        }
    }

    /// A tint is one in every form of a colour, with its own strength.
    func testATintInEveryForm() async throws {
        for color: String in [
            "rgb(255 0 0 / 25%)", "color(srgb 1 0 0 / 0.25)", "lab(50 40 40 / 0.25)", "lch(50 40 40 / 25%)",
            "oklab(0.6 0.1 0.1 / 0.25)", "oklch(0.6 0.15 30 / 0.25)",
        ] {
            try await assertTinted("body{background-color:TINT}", color)
        }
    }

    /// When the appearance changes, the tint is over the other colour of the
    /// surface, also in a mail that lets its background fade.
    func testATintFollowsTheAppearance() async throws {
        for fade: String in ["", ";transition:background-color 5s"] {
            let mail: String = try document("<style>body{background:rgba(255,0,0,0.5)\(fade)}</style><p>Hello</p>")
            for (from, to) in [(NSAppearance.Name.aqua, NSAppearance.Name.darkAqua), (.darkAqua, .aqua)] {
                let shown: [String] = try await pixels(of: mail, Setting(appearance: from, switchesTo: to))
                let expected: [String] = try await pixels(of: mail, Setting(appearance: to))
                assertClose(shown, expected, "\(from.rawValue) \(to.rawValue) \(fade)")
            }
        }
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
