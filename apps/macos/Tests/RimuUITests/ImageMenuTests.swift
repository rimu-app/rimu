import AppKit
import Foundation
import RimuCore
import WebKit
import XCTest

@testable import RimuUI

/// The message web view's image context menu: which items stay, what they
/// ask for, and how an image is opened or saved.
@MainActor
final class ImageMenuTests: XCTestCase {
    /// A 1 px PNG.
    private nonisolated static let png: Data = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    /// Stands in for WebKit's menu target.
    private final class WebKitTarget: NSObject {
        /// The identifiers of the items whose action arrived, in order.
        var forwarded: [String] = []

        /// WebKit's action.
        ///
        /// - Parameter sender: The menu item.
        @objc func forwardContextMenuAction(_ sender: Any?) {
            forwarded.append((sender as? NSMenuItem)?.identifier?.rawValue ?? "?")
        }
    }

    /// A menu like WebKit's, with one item per identifier (`-` is a separator).
    ///
    /// - Parameters:
    ///   - identifiers: WebKit's identifiers without the common prefix.
    ///   - target: The items' target.
    /// - Returns: The menu.
    private func menu(_ identifiers: [String], target: WebKitTarget) -> NSMenu {
        let menu: NSMenu = NSMenu()
        for identifier in identifiers {
            if identifier == "-" {
                menu.addItem(.separator())
                continue
            }
            let item: NSMenuItem = NSMenuItem(
                title: identifier, action: #selector(WebKitTarget.forwardContextMenuAction(_:)), keyEquivalent: "")
            item.target = target
            item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifier" + identifier)
            menu.addItem(item)
        }
        return menu
    }

    /// The identifiers left in a menu, without the common prefix.
    ///
    /// - Parameter menu: The menu.
    /// - Returns: One entry per item; `-` for a separator.
    private func identifiers(_ menu: NSMenu) -> [String] {
        menu.items.map { item in
            item.isSeparatorItem ? "-" : (item.identifier?.rawValue ?? "?").replacingOccurrences(of: "WKMenuItemIdentifier", with: "")
        }
    }

    /// Choose a menu item the way AppKit does.
    ///
    /// - Parameter item: The item.
    private func choose(_ item: NSMenuItem) throws {
        let target: NSObject = try XCTUnwrap(item.target as? NSObject)
        _ = target.perform(try XCTUnwrap(item.action), with: item)
    }

    /// Both image items ask WebKit to open the image, and the address WebKit
    /// then hands over arrives with what was asked.
    func testImageItemsReportTheirIntentWithTheAddress() throws {
        let webKit: WebKitTarget = WebKitTarget()
        let controller: ImageMenuController = ImageMenuController(
            send: { action, target, sender in _ = (target as? NSObject)?.perform(action, with: sender) })
        var received: [String] = []
        controller.onImage = { intent, url in received.append("\(intent) \(url.absoluteString)") }
        let menu: NSMenu = menu(
            ["OpenImageInNewWindow", "DownloadImage", "CopyImage", "-", "ShareMenu"], target: webKit)
        controller.adapt(menu)
        XCTAssertEqual(identifiers(menu), ["OpenImageInNewWindow", "DownloadImage", "CopyImage", "-", "ShareMenu"])
        XCTAssertTrue(menu.items[2].target === webKit, "other items are untouched")

        try choose(menu.items[1])
        XCTAssertEqual(webKit.forwarded, ["WKMenuItemIdentifierOpenImageInNewWindow"])
        controller.receive(URL(string: "rimu-cid:a%40b"))
        try choose(menu.items[0])
        controller.receive(URL(string: "https://example.com/a.png"))
        XCTAssertEqual(received, ["download rimu-cid:a%40b", "open https://example.com/a.png"])

        // An address nobody asked for (WebKit wanting a window by itself) is ignored.
        controller.receive(URL(string: "https://example.com/b.png"))
        XCTAssertEqual(received.count, 2)
    }

    /// Items that cannot work in a message are removed, with the separators they leave behind.
    func testDeadItemsAreRemoved() {
        let webKit: WebKitTarget = WebKitTarget()
        let controller: ImageMenuController = ImageMenuController()
        let link: NSMenu = menu(
            ["OpenLink", "OpenLinkInNewWindow", "DownloadLinkedFile", "CopyLink", "-", "ShareMenu"], target: webKit)
        controller.adapt(link)
        XCTAssertEqual(identifiers(link), ["OpenLink", "CopyLink", "-", "ShareMenu"])

        let page: NSMenu = menu(["GoBack", "GoForward", "Reload", "-", "Copy", "-", "-", "LookUp", "-"], target: webKit)
        controller.adapt(page)
        XCTAssertEqual(identifiers(page), ["Copy", "-", "LookUp"])

        // Without WebKit's open-image item the address cannot be learnt, so Download goes too.
        let odd: NSMenu = menu(["DownloadImage", "CopyImage"], target: webKit)
        controller.adapt(odd)
        XCTAssertEqual(identifiers(odd), ["CopyImage"])
    }

    /// An image that did not load (blocked remote content, a missing inline
    /// image, a failed download) has no "Copy Image" in WebKit's menu. There
    /// is nothing to open or save, so both image items are removed, and
    /// choosing one that was captured before asks WebKit for nothing.
    func testImageItemsAreRemovedForAnImageThatDidNotLoad() throws {
        let webKit: WebKitTarget = WebKitTarget()
        let controller: ImageMenuController = ImageMenuController(
            send: { action, target, sender in _ = (target as? NSObject)?.perform(action, with: sender) })
        var received: Int = 0
        controller.onImage = { _, _ in received += 1 }

        let broken: NSMenu = menu(["OpenImageInNewWindow", "DownloadImage", "-"], target: webKit)
        controller.adapt(broken)
        XCTAssertEqual(identifiers(broken), [])

        let brokenInLink: NSMenu = menu(
            ["OpenLink", "OpenLinkInNewWindow", "CopyLink", "-", "OpenImageInNewWindow", "DownloadImage"], target: webKit)
        controller.adapt(brokenInLink)
        XCTAssertEqual(identifiers(brokenInLink), ["OpenLink", "CopyLink"])

        controller.openImage(nil)
        controller.downloadImage(nil)
        controller.receive(URL(string: "https://example.com/pixel.png"))
        XCTAssertEqual(webKit.forwarded, [])
        XCTAssertEqual(received, 0)
    }

    /// A noted intent is used once and not after its lifetime.
    func testIntentExpires() throws {
        let webKit: WebKitTarget = WebKitTarget()
        var time: Date = Date(timeIntervalSince1970: 1000)
        let controller: ImageMenuController = ImageMenuController(send: { _, _, _ in }, now: { time })
        var received: Int = 0
        controller.onImage = { _, _ in received += 1 }
        let menu: NSMenu = menu(["OpenImageInNewWindow", "DownloadImage", "CopyImage"], target: webKit)
        controller.adapt(menu)
        try choose(menu.items[0])
        time = time.addingTimeInterval(ImageMenuController.intentLifetime + 1)
        controller.receive(URL(string: "https://example.com/a.png"))
        XCTAssertEqual(received, 0)
        try choose(menu.items[0])
        controller.receive(URL(string: "https://example.com/a.png"))
        controller.receive(URL(string: "https://example.com/a.png"))
        XCTAssertEqual(received, 1)
    }

    /// A scratch folder removed after the test.
    ///
    /// - Returns: The folder.
    private func scratch() throws -> URL {
        let folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-image-menu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// The pieces of a test's `MessageImageActions`.
    private struct Rig {
        /// The actions under test.
        let actions: MessageImageActions
        /// Where downloads land.
        let downloads: URL
        /// Files handed to "open".
        let opened: LockedBox<[URL]>
        /// Files reported as downloaded.
        let downloaded: LockedBox<[URL]>
        /// Failures.
        let failures: LockedBox<[String]>
        /// Addresses fetched from the network.
        let fetched: LockedBox<[URL]>
    }

    /// Build actions that write under a scratch folder and answer fetches with `response`.
    ///
    /// - Parameter response: The MIME type, status and bytes a fetch returns.
    /// - Returns: The rig.
    private func rig(response: (mime: String, status: Int, data: Data) = ("image/png", 200, ImageMenuTests.png)) throws -> Rig {
        let base: URL = try scratch()
        let downloads: URL = base.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let opened: LockedBox<[URL]> = LockedBox([])
        let downloaded: LockedBox<[URL]> = LockedBox([])
        let failures: LockedBox<[String]> = LockedBox([])
        let fetched: LockedBox<[URL]> = LockedBox([])
        let actions: MessageImageActions = MessageImageActions(
            session: AttachmentSession(base: base.appendingPathComponent("session")),
            downloads: downloads,
            fetch: { url in
                fetched.update { $0.append(url) }
                let reply: HTTPURLResponse = HTTPURLResponse(
                    url: url, statusCode: response.status, httpVersion: nil, headerFields: ["Content-Type": response.mime])!
                return (response.data, reply)
            },
            openFile: { file in opened.update { $0.append(file) } },
            downloaded: { file in downloaded.update { $0.append(file) } },
            failed: { error in failures.update { $0.append("\(error)") } }
        )
        return Rig(actions: actions, downloads: downloads, opened: opened, downloaded: downloaded, failures: failures, fetched: fetched)
    }

    /// An inline image is read from the message shown and saved to Downloads
    /// under a name that is not taken.
    func testDownloadOfAnInlineImage() async throws {
        let rig: Rig = try rig()
        let asked: LockedBox<[String]> = LockedBox([])
        let loader: CIDSchemeHandler.Loader = { messageID, contentID in
            asked.update { $0.append("\(messageID ?? 0)|\(contentID)") }
            return InlineImage(mime: "image/png", data: ImageMenuTests.png)
        }
        let url: URL = try XCTUnwrap(URL(string: "rimu-cid:logo%40mail.example"))
        let first: URL? = await rig.actions.perform(.download, url: url, messageID: 7, loader: loader)
        let second: URL? = await rig.actions.perform(.download, url: url, messageID: 7, loader: loader)
        XCTAssertEqual(asked.value, ["7|logo@mail.example", "7|logo@mail.example"])
        XCTAssertEqual(first?.lastPathComponent, "image.png")
        XCTAssertEqual(second?.lastPathComponent, "image 2.png")
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(second)), ImageMenuTests.png)
        XCTAssertEqual(first?.deletingLastPathComponent().standardizedFileURL, rig.downloads.standardizedFileURL)
        XCTAssertEqual(rig.downloaded.value.count, 2)
        XCTAssertTrue(rig.fetched.value.isEmpty && rig.opened.value.isEmpty && rig.failures.value.isEmpty)
    }

    /// A remote image is fetched and opened from the session folder; its
    /// name comes from the address and its extension from the type.
    func testOpenOfARemoteImage() async throws {
        let rig: Rig = try rig(response: ("image/jpeg", 200, Data([0xFF, 0xD8, 0xFF, 0xE0])))
        let url: URL = try XCTUnwrap(URL(string: "https://cdn.example/assets/original.command?123"))
        let written: URL? = await rig.actions.perform(.open, url: url, messageID: 7, loader: { _, _ in nil })
        let file: URL = try XCTUnwrap(written)
        XCTAssertEqual(file.lastPathComponent, "original.jpeg")
        XCTAssertEqual(rig.opened.value, [file])
        XCTAssertEqual(rig.fetched.value, [url])
        XCTAssertFalse(file.path.hasPrefix(rig.downloads.path))
    }

    /// Whatever is not an image, was refused, is missing or has an address
    /// of another kind fails without writing a file.
    func testFailures() async throws {
        let html: Rig = try rig(response: ("text/html", 200, Data("<html>".utf8)))
        let remote: URL = try XCTUnwrap(URL(string: "https://example.com/a.png"))
        let none: CIDSchemeHandler.Loader = { _, _ in nil }
        let htmlFile: URL? = await html.actions.perform(.download, url: remote, messageID: 1, loader: none)
        XCTAssertNil(htmlFile)
        let refused: Rig = try rig(response: ("image/png", 404, ImageMenuTests.png))
        let refusedFile: URL? = await refused.actions.perform(.download, url: remote, messageID: 1, loader: none)
        XCTAssertNil(refusedFile)
        let other: Rig = try rig()
        for address in ["rimu-cid:gone", "file:///etc/passwd", "javascript:alert(1)", "rimu-cid:"] {
            let file: URL? = await other.actions.perform(.download, url: try XCTUnwrap(URL(string: address)), messageID: 1, loader: none)
            XCTAssertNil(file, address)
        }
        let notImage: URL? = await other.actions.perform(
            .download, url: try XCTUnwrap(URL(string: "rimu-cid:doc")), messageID: 1,
            loader: { _, _ in InlineImage(mime: "application/pdf", data: Data([1])) })
        XCTAssertNil(notImage)
        XCTAssertEqual(html.failures.value.count + refused.failures.value.count + other.failures.value.count, 7)
        XCTAssertEqual(other.fetched.value, [], "only data and web addresses are fetched")
        for rig in [html, refused, other] {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.downloads.path), [])
        }
    }

    /// An SVG can be saved but is not opened: it would open in a browser and run its scripts.
    func testAnSVGIsSavedButNotOpened() async throws {
        let rig: Rig = try rig(response: ("image/svg+xml", 200, Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)))
        let url: URL = try XCTUnwrap(URL(string: "https://example.com/logo"))
        let opened: URL? = await rig.actions.perform(.open, url: url, messageID: nil, loader: { _, _ in nil })
        XCTAssertNil(opened)
        XCTAssertEqual(rig.opened.value, [])
        XCTAssertEqual(rig.failures.value, ["\(MessageImageError.unsafeToOpen)"])
        let saved: URL? = await rig.actions.perform(.download, url: url, messageID: nil, loader: { _, _ in nil })
        XCTAssertEqual(saved?.lastPathComponent, "logo.svg")
    }

    /// A `data:` image is decoded by the real fetch, with no network.
    func testADataImageIsDecoded() async throws {
        let base: URL = try scratch()
        let actions: MessageImageActions = MessageImageActions(
            session: AttachmentSession(base: base.appendingPathComponent("session")), downloads: base,
            openFile: { _ in }, downloaded: { _ in }, failed: { _ in })
        let url: URL = try XCTUnwrap(URL(string: "data:image/png;base64,\(ImageMenuTests.png.base64EncodedString())"))
        let written: URL? = await actions.perform(.download, url: url, messageID: nil, loader: { _, _ in nil })
        let file: URL = try XCTUnwrap(written)
        XCTAssertEqual(file.lastPathComponent, "image.png")
        XCTAssertEqual(try Data(contentsOf: file), ImageMenuTests.png)
    }

    /// The extension always fits the image type.
    func testFileExtensions() {
        XCTAssertEqual(MessageImageActions.fileExtension(for: "image/png"), "png")
        XCTAssertEqual(MessageImageActions.fileExtension(for: "image/gif"), "gif")
        XCTAssertEqual(MessageImageActions.fileExtension(for: "image/x-rimu7../../sh"), "x")
        XCTAssertEqual(MessageImageActions.fileExtension(for: "image/"), "img")
    }

    /// Navigation delegate that reports the first finished load.
    private final class Loaded: NSObject, WKNavigationDelegate {
        /// Fulfilled when the document finished loading.
        let finished: XCTestExpectation

        /// Create the delegate.
        ///
        /// - Parameter finished: The expectation to fulfil.
        init(finished: XCTestExpectation) {
            self.finished = finished
        }

        /// Fulfil the expectation (called by WebKit).
        ///
        /// - Parameters:
        ///   - webView: The web view.
        ///   - navigation: The navigation.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished.fulfill()
        }
    }

    /// In a real message web view, a right click on an image gives WebKit's
    /// menu; "Download Image" from it reaches `onImage` with the image's
    /// address, and no window is made. The menu itself is emptied before it
    /// can show.
    func testDownloadImageInARealWebView() async throws {
        let handler: CIDSchemeHandler = CIDSchemeHandler { _, _ in InlineImage(mime: "image/png", data: ImageMenuTests.png) }
        let webView: MessageWebView.FittingWebView = MessageWebView.FittingWebView(
            frame: CGRect(x: 0, y: 0, width: 300, height: 200),
            configuration: MessageWebViewConfiguration.make(schemeHandler: handler))
        let window: NSWindow = NSWindow(
            contentRect: CGRect(x: -20000, y: -20000, width: 300, height: 200), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.orderBack(nil)
        addTeardownBlock { @MainActor in window.close() }

        let controller: ImageMenuController = ImageMenuController()
        webView.uiDelegate = controller
        let asked: XCTestExpectation = expectation(description: "the image's address arrived")
        var received: [String] = []
        controller.onImage = { intent, url in
            received.append("\(intent) \(url.absoluteString)")
            asked.fulfill()
        }
        var shown: [String] = []
        webView.onWillOpenMenu = { menu in
            controller.adapt(menu)
            shown = menu.items.compactMap { $0.identifier?.rawValue }
            let download: NSMenuItem? = menu.items.first { $0.identifier?.rawValue == ImageMenuController.Item.downloadImage }
            menu.removeAllItems()
            DispatchQueue.main.async {
                if let download, let action = download.action {
                    NSApp.sendAction(action, to: download.target, from: download)
                }
            }
        }

        let finished: XCTestExpectation = expectation(description: "document loaded")
        let loaded: Loaded = Loaded(finished: finished)
        webView.navigationDelegate = loaded
        webView.loadHTMLString(
            "<body style='margin:0'><img src='rimu-cid:pic' style='display:block;width:100px;height:100px'></body>", baseURL: nil)
        await fulfillment(of: [finished], timeout: 10)
        try await Task.sleep(for: .milliseconds(300))

        let point: NSPoint = webView.convert(NSPoint(x: 30, y: webView.isFlipped ? 30 : webView.bounds.height - 30), to: nil)
        let click: NSEvent = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        webView.rightMouseDown(with: click)
        await fulfillment(of: [asked], timeout: 10)

        XCTAssertEqual(received, ["download rimu-cid:pic"])
        XCTAssertTrue(shown.contains(ImageMenuController.Item.openImage) && shown.contains(ImageMenuController.Item.downloadImage))
    }

    /// In a real message web view, a right click on an image that did not
    /// load (here a remote one the mail's policy blocks, and an inline one
    /// the message does not have) leaves nothing of WebKit's menu, so no
    /// menu shows and nothing can fetch the image.
    func testNoImageItemsInARealWebViewForAnImageThatDidNotLoad() async throws {
        for source in ["https://example.invalid/pixel.png", "rimu-cid:missing"] {
            let handler: CIDSchemeHandler = CIDSchemeHandler { _, _ in nil }
            let webView: MessageWebView.FittingWebView = MessageWebView.FittingWebView(
                frame: CGRect(x: 0, y: 0, width: 300, height: 200),
                configuration: MessageWebViewConfiguration.make(schemeHandler: handler))
            let window: NSWindow = NSWindow(
                contentRect: CGRect(x: -20000, y: -20000, width: 300, height: 200), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = webView
            window.orderBack(nil)
            addTeardownBlock { @MainActor in window.close() }

            let controller: ImageMenuController = ImageMenuController()
            webView.uiDelegate = controller
            var received: [String] = []
            controller.onImage = { intent, url in received.append("\(intent) \(url.absoluteString)") }
            let opened: XCTestExpectation = expectation(description: "the menu was about to open for \(source)")
            var offered: [String] = ["?"]
            var left: [String] = ["?"]
            webView.onWillOpenMenu = { menu in
                offered = menu.items.compactMap { $0.identifier?.rawValue }
                controller.adapt(menu)
                left = menu.items.map { $0.identifier?.rawValue ?? "-" }
                menu.removeAllItems()
                opened.fulfill()
            }

            let finished: XCTestExpectation = expectation(description: "document loaded")
            let loaded: Loaded = Loaded(finished: finished)
            webView.navigationDelegate = loaded
            webView.loadHTMLString(
                "<html><head><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; "
                    + "style-src 'unsafe-inline'; img-src data: rimu-cid:\"></head><body style='margin:0'>"
                    + "<img src='\(source)' style='display:block;width:100px;height:100px'></body></html>",
                baseURL: nil)
            await fulfillment(of: [finished], timeout: 10)
            try await Task.sleep(for: .milliseconds(300))

            let point: NSPoint = webView.convert(NSPoint(x: 30, y: webView.isFlipped ? 30 : webView.bounds.height - 30), to: nil)
            let click: NSEvent = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            webView.rightMouseDown(with: click)
            await fulfillment(of: [opened], timeout: 10)

            XCTAssertTrue(offered.contains(ImageMenuController.Item.openImage), "WebKit still offers the items for \(source)")
            XCTAssertEqual(left, [], source)
            XCTAssertEqual(received, [], source)
        }
    }
}
