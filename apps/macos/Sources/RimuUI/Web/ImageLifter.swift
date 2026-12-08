import CryptoKit
import Foundation
import RimuCore

/// Gets the bytes of the pictures the darken script names as candidates,
/// lifts their dark ink (`ImageLift`) and hands back `data:` URLs to put in
/// their place. The work runs on this actor, off the main thread.
///
/// Where the bytes come from:
///
/// - `rimu-cid:` pictures: the message's inline image, through the same
///   loader that serves it to the web view. No network.
/// - `https:` and `http:` pictures: only when the document being shown
///   already allows remote images (`allowsRemoteImages(in:)` reads the
///   core's Content-Security-Policy); then one request per picture, with no
///   cookies, cache or stored credentials, 10 seconds without data, 20 in
///   all, and at most `maxRemoteBytes`. With remote content blocked nothing
///   is fetched, whatever the candidates say.
/// - Anything else is left alone.
///
/// Results are kept for the life of the app: by a hash of the picture's
/// bytes (also "nothing to lift"), and for remote pictures by address too, so
/// showing a mail again fetches and computes nothing.
public actor ImageLifter {
    /// Fetches a remote picture's bytes; `nil` when it cannot be had.
    public typealias RemoteFetch = @Sendable (URL) async -> Data?

    /// The lifter the message views share.
    public static let shared: ImageLifter = ImageLifter()
    /// The most bytes of a remote picture that are fetched.
    public static let maxRemoteBytes: Int = 5 * 1024 * 1024
    /// The most candidates of one document that are looked at.
    public static let maxCandidates: Int = 40

    /// What became of a picture.
    enum Outcome: Sendable, Equatable {
        /// Lifted: the `data:` URL of the new PNG.
        case lifted(String)
        /// Looked at and left alone.
        case unchanged
    }

    /// Fetches remote pictures.
    private let fetch: RemoteFetch
    /// Most outcomes kept.
    private let limit: Int
    /// Most bytes of `data:` URLs kept.
    private let byteLimit: Int
    /// Outcomes by the SHA-256 of the picture's bytes.
    private var outcomes: [Data: Outcome] = [:]
    /// Hashes in order of last use, oldest first.
    private var order: [Data] = []
    /// The bytes of `data:` URLs kept now.
    private var storedBytes: Int = 0
    /// The hash of the bytes a remote address gave.
    private var remoteHashes: [String: Data] = [:]

    /// Create a lifter.
    ///
    /// - Parameters:
    ///   - limit: Most outcomes kept; the least recently used go first.
    ///   - byteLimit: Most bytes of lifted pictures kept.
    ///   - fetch: Fetches remote pictures; defaults to `ephemeralFetch`.
    public init(limit: Int = 128, byteLimit: Int = 32 * 1024 * 1024, fetch: @escaping RemoteFetch = ImageLifter.ephemeralFetch) {
        self.limit = limit
        self.byteLimit = byteLimit
        self.fetch = fetch
    }

    /// Fetch a remote picture without cookies, cache or stored credentials,
    /// within 10 seconds without data and 20 in all, and at most `maxRemoteBytes`.
    public static let ephemeralFetch: RemoteFetch = { url in
        let fetch: MessageImageActions.Fetch = MessageImageActions.boundedFetch(maxBytes: maxRemoteBytes) {
            let configuration: URLSessionConfiguration = MessageImageActions.ephemeralConfiguration()
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 10
            configuration.timeoutIntervalForResource = 20
            return configuration
        }
        return try? await fetch(url).0
    }

    /// Whether a core document lets remote images load: its
    /// Content-Security-Policy (the first in the document, which the core
    /// writes at the top of the head) lists `https:` under `img-src`.
    ///
    /// - Parameter document: The document being shown.
    /// - Returns: `true` only for a rendering with remote content allowed.
    public nonisolated static func allowsRemoteImages(in document: String) -> Bool {
        guard let meta = document.range(of: "http-equiv=\"Content-Security-Policy\" content=\""),
            let end = document[meta.upperBound...].firstIndex(of: "\"")
        else { return false }
        for directive in document[meta.upperBound..<end].split(separator: ";") {
            let words: [Substring] = directive.split(separator: " ")
            if words.first == "img-src" {
                return words.dropFirst().contains("https:")
            }
        }
        return false
    }

    /// The lifted replacement for a candidate picture.
    ///
    /// - Parameters:
    ///   - source: The picture's address as the page has it.
    ///   - allowsRemote: Whether the document shown allows remote images.
    ///   - inline: Loads a `rimu-cid:` picture of the message shown.
    /// - Returns: A `data:image/png;base64,…` URL, or `nil` when the picture
    ///   stays as it is (nothing to lift, no bytes, or not allowed).
    public func dataURL(
        for source: String, allowsRemote: Bool, inline: @Sendable (URL) async -> InlineImage?
    ) async -> String? {
        guard let url = URL(string: source), let scheme = url.scheme?.lowercased() else { return nil }
        let bytes: Data?
        if scheme == CIDURL.scheme {
            bytes = await inline(url)?.data
        } else if scheme == "https" || scheme == "http" {
            guard allowsRemote else { return nil }
            if let known = remoteHashes[source], let outcome = outcomes[known] {
                touch(known)
                return Self.url(of: outcome)
            }
            bytes = await fetch(url)
            if let bytes {
                remoteHashes[source] = Self.hash(bytes)
            }
        } else {
            return nil
        }
        guard let bytes else { return nil }
        return Self.url(of: outcome(for: bytes))
    }

    /// The outcome for a picture's bytes, from the cache or worked out now.
    ///
    /// - Parameter bytes: The encoded picture.
    /// - Returns: The outcome.
    func outcome(for bytes: Data) -> Outcome {
        let key: Data = Self.hash(bytes)
        if let known = outcomes[key] {
            touch(key)
            return known
        }
        let outcome: Outcome
        if let png = ImageLift.lifted(imageData: bytes) {
            outcome = .lifted("data:image/png;base64," + png.base64EncodedString())
        } else {
            outcome = .unchanged
        }
        store(outcome, for: key)
        return outcome
    }

    /// How many outcomes are kept now.
    var count: Int {
        outcomes.count
    }

    /// Keep an outcome, dropping the least recently used beyond the limits.
    ///
    /// - Parameters:
    ///   - outcome: The outcome.
    ///   - key: The hash of the picture's bytes.
    private func store(_ outcome: Outcome, for key: Data) {
        outcomes[key] = outcome
        order.append(key)
        storedBytes += Self.size(of: outcome)
        while order.count > 1, order.count > limit || storedBytes > byteLimit {
            let oldest: Data = order.removeFirst()
            if let dropped = outcomes.removeValue(forKey: oldest) {
                storedBytes -= Self.size(of: dropped)
            }
        }
        if remoteHashes.count > 4 * limit {
            remoteHashes = remoteHashes.filter { outcomes[$0.value] != nil }
        }
    }

    /// Mark an outcome as just used.
    ///
    /// - Parameter key: The hash of the picture's bytes.
    private func touch(_ key: Data) {
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
            order.append(key)
        }
    }

    /// The SHA-256 of a picture's bytes.
    ///
    /// - Parameter bytes: The bytes.
    /// - Returns: The digest.
    private static func hash(_ bytes: Data) -> Data {
        Data(SHA256.hash(data: bytes))
    }

    /// The bytes an outcome holds in the cache.
    ///
    /// - Parameter outcome: The outcome.
    /// - Returns: The length of its `data:` URL, or 0.
    private static func size(of outcome: Outcome) -> Int {
        switch outcome {
        case .lifted(let url):
            return url.utf8.count
        case .unchanged:
            return 0
        }
    }

    /// The replacement URL of an outcome.
    ///
    /// - Parameter outcome: The outcome.
    /// - Returns: The `data:` URL, or `nil` for a picture left alone.
    private static func url(of outcome: Outcome) -> String? {
        switch outcome {
        case .lifted(let url):
            return url
        case .unchanged:
            return nil
        }
    }
}
