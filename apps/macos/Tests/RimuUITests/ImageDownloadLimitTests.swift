import Foundation
import XCTest

@testable import RimuUI

/// Answers requests from a table of canned responses, in chunks, and counts
/// the bytes it handed over.
final class StubImageProtocol: URLProtocol {
    /// A canned response.
    struct Reply: Sendable {
        /// The header fields.
        let headers: [String: String]
        /// The body.
        let body: Data
    }

    /// Replies by absolute address.
    static let replies: LockedBox<[String: Reply]> = LockedBox([:])
    /// Bytes handed to the client, by absolute address.
    static let delivered: LockedBox<[String: Int]> = LockedBox([:])
    /// The chunk size the body is delivered in.
    static let chunk: Int = 256

    /// Handle every request.
    ///
    /// - Parameter request: The request.
    /// - Returns: `true`.
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    /// The request unchanged.
    ///
    /// - Parameter request: The request.
    /// - Returns: The same request.
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    /// Deliver the canned reply chunk by chunk, stopping once stopped.
    override func startLoading() {
        guard let url = request.url, let reply = Self.replies.value[url.absoluteString] else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        let response: HTTPURLResponse = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var offset: Int = 0
        while offset < reply.body.count, !stopped.value {
            let end: Int = min(offset + Self.chunk, reply.body.count)
            client?.urlProtocol(self, didLoad: reply.body.subdata(in: offset..<end))
            Self.delivered.update { $0[url.absoluteString, default: 0] += end - offset }
            offset = end
            Thread.sleep(forTimeInterval: 0.001)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    /// Whether the loading was stopped.
    private let stopped: LockedBox<Bool> = LockedBox(false)

    /// Stop delivering.
    override func stopLoading() {
        stopped.update { $0 = true }
    }
}

/// Counts how many bytes are pulled from it.
private struct CountingBytes: AsyncSequence, Sendable {
    typealias Element = UInt8

    /// How many bytes it yields.
    let total: Int
    /// Bytes pulled so far.
    let pulled: LockedBox<Int>

    /// The iterator.
    struct AsyncIterator: AsyncIteratorProtocol {
        /// Bytes left.
        var left: Int
        /// Bytes pulled so far.
        let pulled: LockedBox<Int>

        /// The next byte, counted.
        ///
        /// - Returns: A byte, or `nil` at the end.
        mutating func next() async -> UInt8? {
            guard left > 0 else {
                return nil
            }
            left -= 1
            pulled.update { $0 += 1 }
            return 0x42
        }
    }

    /// Start iterating.
    ///
    /// - Returns: The iterator.
    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(left: total, pulled: pulled)
    }
}

/// Remote images are capped while they stream, not after they are buffered.
final class ImageDownloadLimitTests: XCTestCase {
    /// A session configuration served by `StubImageProtocol`.
    ///
    /// - Returns: The configuration.
    @Sendable private static func stubConfiguration() -> URLSessionConfiguration {
        let configuration: URLSessionConfiguration = MessageImageActions.ephemeralConfiguration()
        configuration.protocolClasses = [StubImageProtocol.self]
        return configuration
    }

    /// Register a reply at a fresh address.
    ///
    /// - Parameters:
    ///   - body: The body.
    ///   - headers: The header fields.
    /// - Returns: The address.
    private func serve(_ body: Data, headers: [String: String]) -> URL {
        let url: URL = URL(string: "https://images.example/\(UUID().uuidString).png")!
        StubImageProtocol.replies.update { $0[url.absoluteString] = StubImageProtocol.Reply(headers: headers, body: body) }
        return url
    }

    /// Collecting stops as soon as the limit is passed.
    func testCollectStopsAtTheLimit() async throws {
        let pulled: LockedBox<Int> = LockedBox(0)
        do {
            _ = try await MessageImageActions.collect(CountingBytes(total: 10_000, pulled: pulled), expectedLength: -1, limit: 100)
            XCTFail("a body over the limit is refused")
        } catch let error as MessageImageError {
            XCTAssertEqual(error, .tooLarge)
        }
        XCTAssertEqual(pulled.value, 101)
        let small: Data = try await MessageImageActions.collect(CountingBytes(total: 100, pulled: LockedBox(0)), expectedLength: 100, limit: 100)
        XCTAssertEqual(small.count, 100)
    }

    /// A declared length over the limit is refused before the body is read.
    func testDeclaredLengthOverTheLimitIsRefused() async throws {
        let url: URL = serve(Data(count: 4096), headers: ["Content-Type": "image/png", "Content-Length": "4096"])
        let fetch: MessageImageActions.Fetch = MessageImageActions.boundedFetch(maxBytes: 1000, configuration: ImageDownloadLimitTests.stubConfiguration)
        do {
            _ = try await fetch(url)
            XCTFail("a declared length over the limit is refused")
        } catch let error as MessageImageError {
            XCTAssertEqual(error, .tooLarge)
        }
    }

    /// A body with no declared length that grows past the limit is refused
    /// without being read to the end.
    func testStreamedBodyOverTheLimitIsRefused() async throws {
        let url: URL = serve(Data(count: 2 * 1024 * 1024), headers: ["Content-Type": "image/png"])
        let fetch: MessageImageActions.Fetch = MessageImageActions.boundedFetch(maxBytes: 1000, configuration: ImageDownloadLimitTests.stubConfiguration)
        do {
            _ = try await fetch(url)
            XCTFail("a body over the limit is refused")
        } catch let error as MessageImageError {
            XCTAssertEqual(error, .tooLarge)
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertLessThan(StubImageProtocol.delivered.value[url.absoluteString] ?? 0, 2 * 1024 * 1024, "the download was stopped")
    }

    /// A small image comes through whole.
    func testASmallImageComesThrough() async throws {
        let body: Data = Data((0..<900).map { UInt8($0 % 251) })
        let url: URL = serve(body, headers: ["Content-Type": "image/png", "Content-Length": "900"])
        let fetch: MessageImageActions.Fetch = MessageImageActions.boundedFetch(maxBytes: 1000, configuration: ImageDownloadLimitTests.stubConfiguration)
        let (data, response): (Data, URLResponse) = try await fetch(url)
        XCTAssertEqual(data, body)
        XCTAssertEqual(response.mimeType, "image/png")
    }

    /// The live fetch has an overall deadline as well as an idle one.
    func testTheLiveConfigurationHasADeadline() {
        let configuration: URLSessionConfiguration = MessageImageActions.ephemeralConfiguration()
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 30)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 120)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCache)
    }
}
