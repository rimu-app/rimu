import AppKit
import RimuCore
import SwiftUI
import WebKit
import XCTest

@testable import RimuUI

/// Message bodies in a real SwiftUI hierarchy with the app's pool started:
/// SwiftUI takes a reused web view into a new body's place, and the body
/// renders and is sized like one in a new view.
///
/// `WebViewReuseTests` drives the message view's functions by hand; this
/// test lets SwiftUI call them (`makeCoordinator`, `makeNSView`,
/// `updateNSView`, `dismantleNSView`) in its own order, with the body
/// identified per message as in the reading pane.
@MainActor
final class HostedBodyReuseTests: XCTestCase {
    /// Which message the hosted view shows.
    @MainActor
    @Observable
    fileprivate final class Selection {
        /// The index of the message shown.
        var current: Int = 0
        /// The heights the bodies reported, by message.
        var heights: [Int: CGFloat] = [:]
    }

    /// One message body at a time, replaced when the selection changes.
    private struct Pane: View {
        /// The documents, by message.
        let documents: [String]
        /// The message shown.
        let selection: Selection

        /// The current message's body, with an identity of its own.
        var body: some View {
            let index: Int = selection.current
            VStack(spacing: 0) {
                FittedMessageBody(
                    document: documents[index], messageID: UInt64(1000 + index), loader: { _, _ in nil },
                    onHeight: { height in selection.heights[index] = height }
                )
                .id(index)
                Spacer(minLength: 0)
            }
            .frame(width: 600, height: 900, alignment: .top)
        }
    }

    /// The core's document head around a body.
    ///
    /// - Parameter body: The body's HTML.
    /// - Returns: The document, as the core writes one for HTML mail.
    private func document(body: String) throws -> String {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-hosted-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let preview: String = service.previewMarkdown(markdown: "x")
        let end: Range<String.Index> = try XCTUnwrap(preview.range(of: "</head>"))
        return String(preview[..<end.upperBound]) + "\n<body style=\"margin:0\">\n\(body)\n</body>\n</html>\n"
    }

    /// Every web view under a view.
    ///
    /// - Parameter view: The root.
    /// - Returns: The web views, in subview order.
    private func webViews(in view: NSView) -> [WKWebView] {
        if let webView: WKWebView = view as? WKWebView {
            return [webView]
        }
        return view.subviews.flatMap(webViews(in:))
    }

    /// Wait until the hosted pane shows a message: its body reported a
    /// height and the one web view in the hierarchy holds its marker.
    ///
    /// - Parameters:
    ///   - index: The message.
    ///   - marker: Text only that message has.
    ///   - host: The hosting view.
    ///   - selection: The selection.
    /// - Returns: The web view showing the message.
    private func shown(index: Int, marker: String, in host: NSView, selection: Selection) async throws -> WKWebView {
        for _ in 0..<600 {
            host.layoutSubtreeIfNeeded()
            let views: [WKWebView] = webViews(in: host)
            if views.count == 1, selection.heights[index] != nil,
                let text = try? await views[0].evaluateJavaScript("document.body.innerText") as? String, text.contains(marker)
            {
                return views[0]
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("message \(index) did not show")
        throw CancellationError()
    }

    /// Wait until SwiftUI gave a web view its body's height.
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - height: The height expected.
    ///   - host: The hosting view.
    private func settle(_ webView: WKWebView, at height: CGFloat, in host: NSView) async throws {
        for _ in 0..<200 where abs(webView.frame.height - height) > 1 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Messages shown one after another: each shows only its own document
    /// at its own height, in a view SwiftUI sized to it, and by the fourth
    /// at least one of them is in a view that showed another message before.
    func testSwiftUIShowsTheNextBodyInAReusedView() async throws {
        let pool: MessageWebViewPool = MessageWebViewPool.shared
        XCTAssertEqual(pool.capacity, 0, "the app's pool is off in tests until one starts it")
        pool.start(capacity: 2, prewarm: 2)
        await pool.settle()
        defer { pool.stop() }
        XCTAssertEqual(pool.spareCount, 2)

        let markers: [String] = ["ALPHA", "BRAVO", "CHARLIE"]
        let heights: [CGFloat] = [700, 240, 410]
        let documents: [String] = try (0..<3).map { index in
            try document(body: "<div style=\"height:\(Int(heights[index]))px\">\(markers[index]) mail</div>")
        }
        let selection: Selection = Selection()
        let host: NSHostingView<Pane> = NSHostingView(rootView: Pane(documents: documents, selection: selection))
        let window: NSWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        defer { window.close() }

        var used: [WKWebView] = []
        var reuses: Int = 0
        for index in [0, 1, 2, 0, 1] {
            selection.heights[index] = nil
            selection.current = index
            let webView: WKWebView = try await shown(index: index, marker: markers[index], in: host, selection: selection)
            if used.contains(where: { $0 === webView }) {
                reuses += 1
            }
            if let previous = used.last {
                XCTAssertFalse(webView === previous, "a body never gets the view of the body it replaces")
            }
            used.append(webView)
            XCTAssertEqual(try XCTUnwrap(selection.heights[index]), heights[index], accuracy: 1, markers[index])
            let page: Any? = try await webView.evaluateJavaScript("document.body.innerText")
            let text: String = try XCTUnwrap(page as? String)
            for other in markers where other != markers[index] {
                XCTAssertFalse(text.contains(other), "\(markers[index]) shows nothing of \(other)")
            }
            try await settle(webView, at: heights[index], in: host)
            XCTAssertEqual(webView.frame.height, heights[index], accuracy: 1, "SwiftUI sized the view to \(markers[index])")
            XCTAssertEqual(webView.frame.width, 600, accuracy: 1)
            XCTAssertNotNil(webView.window)
            XCTAssertFalse(webView.isHidden)
            XCTAssertEqual(webView.pageZoom, 1, accuracy: 0.001)
            await pool.settle()
            XCTAssertLessThanOrEqual(pool.spareCount, 2)
        }
        XCTAssertGreaterThanOrEqual(reuses, 2, "views that showed one mail showed another")
    }
}
