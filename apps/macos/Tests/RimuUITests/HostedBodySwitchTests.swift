import AppKit
import Network
import RimuCore
import SwiftUI
import WebKit
import XCTest

@testable import RimuUI

/// Switching quickly between message bodies in a real SwiftUI hierarchy:
/// whatever the pace and the order, the body shown in the end is measured
/// (its spinner goes) within a deadline, at its own height, and shows its
/// own mail. Run with the app's pool reusing views, only prewarming them,
/// and off.
///
/// One body's mail is allowed remote content (its view is never reused),
/// one has an inline image that takes its time.
@MainActor
final class HostedBodySwitchTests: XCTestCase {
    /// Which message the hosted view shows.
    @MainActor
    @Observable
    fileprivate final class Selection {
        /// The index of the message shown.
        var current: Int = 0
    }

    /// One message body at a time, replaced when the selection changes.
    private struct Pane: View {
        /// The documents, by message.
        let documents: [String]
        /// A picture for the inline image.
        let picture: Data
        /// The message shown.
        let selection: Selection

        /// The current message's body, with an identity of its own.
        var body: some View {
            let index: Int = selection.current
            let picture: Data = self.picture
            VStack(spacing: 0) {
                FittedMessageBody(
                    document: documents[index], messageID: UInt64(2000 + index),
                    loader: { _, _ in
                        // The inline image of the third mail is slow.
                        try? await Task.sleep(for: .milliseconds(250))
                        return InlineImage(mime: "image/png", data: picture)
                    }
                )
                .id(index)
                Spacer(minLength: 0)
            }
            .frame(width: 600, height: 900, alignment: .top)
        }
    }

    /// A web server on this Mac that answers every request with a small
    /// picture after a delay: the remote pictures of the first mail.
    fileprivate final class PictureServer: @unchecked Sendable {
        /// The listener.
        private let listener: NWListener
        /// The picture served.
        private let picture: Data
        /// How long a request waits for its answer.
        private let delay: DispatchTimeInterval
        /// The queue everything runs on.
        private let queue: DispatchQueue = DispatchQueue(label: "rimu.test.pictures")
        /// How many requests were answered.
        private(set) var answered: Int = 0

        /// Start the server on a free port.
        ///
        /// - Parameters:
        ///   - picture: The picture served.
        ///   - delay: How long a request waits for its answer.
        init(picture: Data, delay: DispatchTimeInterval) throws {
            self.picture = picture
            self.delay = delay
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [weak self] connection in
                self?.serve(connection)
            }
            listener.start(queue: queue)
        }

        /// The port, once the listener is ready.
        ///
        /// - Returns: The port.
        func port() async throws -> UInt16 {
            for _ in 0..<200 {
                if let port: UInt16 = listener.port?.rawValue, port != 0 {
                    return port
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw CocoaError(.featureUnsupported)
        }

        /// Answer one connection's request and close it.
        ///
        /// - Parameter connection: The connection.
        private func serve(_ connection: NWConnection) {
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, _, _ in
                guard let self else {
                    return
                }
                self.queue.asyncAfter(deadline: .now() + self.delay) {
                    let head: String =
                        "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(self.picture.count)\r\nConnection: close\r\n\r\n"
                    self.answered += 1
                    connection.send(content: Data(head.utf8) + self.picture, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }

        /// Stop listening.
        func stop() {
            listener.cancel()
        }
    }

    /// The markers of the three mails.
    private static let markers: [String] = ["ALPHA", "BRAVO", "CHARLIE"]
    /// How many paragraphs each has: their heights depend on the width
    /// they are laid out at, as real mail's do.
    private static let paragraphs: [Int] = [60, 8, 25]
    /// Their heights at the pane's width, measured before the switching starts.
    private var heights: [CGFloat] = []

    /// The three documents: the first allowed remote content, the third
    /// with an inline image.
    ///
    /// - Parameter port: The port of the server with the remote pictures.
    /// - Returns: The documents, as the core writes them.
    private func documents(port: UInt16) throws -> [String] {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-switch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service: RimuMailService = try RimuMailService.open(dataDirectory: directory, semantic: false)
        let preview: String = service.previewMarkdown(markdown: "x")
        let end: Range<String.Index> = try XCTUnwrap(preview.range(of: "</head>"))
        let head: String = String(preview[..<end.upperBound])
        let remoteHead: String = head.replacingOccurrences(of: "img-src data: rimu-cid:", with: "img-src data: rimu-cid: https: http:")
        let remote: String = (1...4).map { "<img src=\"http://127.0.0.1:\(port)/p\($0).png\" width=\"10\" height=\"10\">" }.joined()
        XCTAssertTrue(MessageWebViewPool.mayReachTheNetwork(remoteHead))
        XCTAssertFalse(MessageWebViewPool.mayReachTheNetwork(head))
        let paragraph: String =
            "<p>After two winters of work the last caisson was floated into place on Tuesday, and the pilots say the swell "
            + "inside the basin is already half of what it was. <a href=\"https://example.com/story\">Read more</a></p>"
        let body: (Int, String) -> String = { index, extra in
            "\n<body>\n<p>\(Self.markers[index]) mail\(extra)</p><table width=\"100%\"><tr><td>"
                + String(repeating: paragraph, count: Self.paragraphs[index]) + "</td></tr></table>\n</body>\n</html>\n"
        }
        return [
            remoteHead + body(0, " " + remote),
            head + body(1, ""),
            head + body(2, " <img src=\"rimu-cid:logo\" width=\"10\" height=\"10\">"),
        ]
    }

    /// A small PNG.
    ///
    /// - Returns: Its bytes.
    private func picture() throws -> Data {
        let bitmap: NSBitmapImageRep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 10, pixelsHigh: 10, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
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

    /// The height the one web view in the hierarchy has been given: `nil`
    /// while its body is not measured (the view is collapsed) or the view
    /// does not hold the message's marker.
    ///
    /// - Parameters:
    ///   - index: The message.
    ///   - host: The hosting view.
    /// - Returns: The height.
    private func measuredHeight(of index: Int, in host: NSView) async -> CGFloat? {
        let views: [WKWebView] = webViews(in: host)
        guard views.count == 1, views[0].frame.height > BodyLayout.collapsedHeight else {
            return nil
        }
        let text: String? = try? await views[0].evaluateJavaScript("document.body.innerText") as? String
        guard text?.contains(Self.markers[index]) ?? false else {
            return nil
        }
        return views[0].frame.height
    }

    /// Show each message calmly, each in a new view, and note its height.
    ///
    /// - Parameters:
    ///   - selection: The selection.
    ///   - host: The hosting view.
    private func noteHeights(selection: Selection, host: NSView) async throws {
        heights = []
        for index in Self.markers.indices {
            selection.current = index
            var height: CGFloat?
            for _ in 0..<500 where height == nil {
                try await Task.sleep(for: .milliseconds(10))
                height = await measuredHeight(of: index, in: host)
            }
            try await Task.sleep(for: .milliseconds(400))
            let settled: CGFloat? = await measuredHeight(of: index, in: host)
            heights.append(try XCTUnwrap(settled, "message \(index) was measured"))
        }
        XCTAssertGreaterThan(heights[0], heights[2])
        XCTAssertGreaterThan(heights[2], heights[1])
    }

    /// Switch through patterns of messages at several paces and check the
    /// last one of each is shown in time.
    ///
    /// - Parameters:
    ///   - capacity: The spares the app's pool keeps (0: pool off).
    ///   - reusesKits: Whether returned views are reused.
    private func switchAround(capacity: Int, reusesKits: Bool) async throws {
        let pool: MessageWebViewPool = MessageWebViewPool.shared
        let reusedBefore: Bool = pool.reusesKits
        defer {
            pool.stop()
            pool.reusesKits = reusedBefore
        }
        let delay: Int = Int(ProcessInfo.processInfo.environment["RIMU_SWITCH_PICTURE_DELAY"] ?? "") ?? 20
        let server: PictureServer = try PictureServer(picture: try picture(), delay: .milliseconds(delay))
        defer { server.stop() }
        let selection: Selection = Selection()
        let host: NSHostingView<Pane> = NSHostingView(
            rootView: Pane(documents: try documents(port: try await server.port()), picture: try picture(), selection: selection))
        let window: NSWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        defer { window.close() }

        // With the pool still off: what each mail measures in a new view.
        try await noteHeights(selection: selection, host: host)
        pool.reusesKits = reusesKits
        if capacity > 0 {
            pool.start(capacity: capacity, prewarm: capacity)
            await pool.settle()
        }

        let patterns: [[Int]] = [[0, 1, 0], [1, 0, 1], [0, 1, 0, 1, 0], [0, 1, 2, 0], [2, 0, 2, 1], [0, 2, 1, 2, 0, 1, 0]]
        let gaps: [Int] = [0, 3, 10, 30, 80, 150, 300, 600]
        let repeats: Int = Int(ProcessInfo.processInfo.environment["RIMU_SWITCH_REPEATS"] ?? "") ?? 1
        let limit: Duration = .seconds(TestPace.limit(1.5, onGitHub: 10))
        var late: [String] = []
        var wrong: [String] = []
        for _ in 0..<repeats {
            for pattern in patterns {
                for gap in gaps {
                    for index in pattern {
                        selection.current = index
                        if gap == 0 {
                            await Task.yield()
                        } else {
                            try await Task.sleep(for: .milliseconds(gap))
                        }
                    }
                    let last: Int = try XCTUnwrap(pattern.last)
                    let begin: ContinuousClock.Instant = ContinuousClock.now
                    var shown: Bool = false
                    while !shown, ContinuousClock.now - begin < limit {
                        if let height = await measuredHeight(of: last, in: host) {
                            if abs(height - heights[last]) <= 1 {
                                shown = true
                            } else if wrong.last != "\(pattern) every \(gap) ms: \(height)" {
                                wrong.append("\(pattern) every \(gap) ms: \(height)")
                            }
                        }
                        if !shown {
                            try await Task.sleep(for: .milliseconds(10))
                        }
                    }
                    if !shown {
                        late.append("\(pattern) every \(gap) ms")
                    }
                }
            }
        }
        XCTAssertGreaterThan(server.answered, 0, "the remote pictures were asked for")
        XCTAssertEqual(late, [], "bodies not shown and measured within \(limit)")
        XCTAssertEqual(wrong, [], "bodies given a height that is not theirs (expected \(heights))")
    }

    /// With views reused.
    func testEveryBodyIsShownWhenSwitchingQuicklyWithReuse() async throws {
        try await switchAround(capacity: 2, reusesKits: true)
    }

    /// With views only prewarmed, each showing one mail.
    func testEveryBodyIsShownWhenSwitchingQuicklyWithoutReuse() async throws {
        try await switchAround(capacity: 2, reusesKits: false)
    }

    /// With the pool off: every body builds its own view, as before the pool.
    func testEveryBodyIsShownWhenSwitchingQuicklyWithoutPool() async throws {
        try await switchAround(capacity: 0, reusesKits: true)
    }
}
