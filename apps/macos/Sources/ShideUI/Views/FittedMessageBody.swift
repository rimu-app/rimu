import SwiftUI

/// Remembers how tall message bodies turned out, so a message opened again
/// gets its space at once instead of growing after it loads.
@MainActor
public final class BodyHeightCache {
    /// The cache shared by the reading pane.
    public static let shared: BodyHeightCache = BodyHeightCache()

    /// What a height belongs to: a message and the exact document shown
    /// (loading remote content changes the document, and its height).
    public struct Key: Hashable, Sendable {
        /// The message.
        public let messageID: UInt64
        /// A hash of the rendered document.
        public let documentHash: Int

        /// Make a key.
        ///
        /// - Parameters:
        ///   - messageID: The message.
        ///   - document: The rendered document.
        public init(messageID: UInt64, document: String) {
            self.messageID = messageID
            self.documentHash = document.hashValue
        }
    }

    /// Most heights kept; the oldest are dropped beyond this.
    private let limit: Int
    /// The heights.
    private var heights: [Key: CGFloat] = [:]
    /// Keys in the order they were stored, oldest first.
    private var order: [Key] = []

    /// Create a cache.
    ///
    /// - Parameter limit: Most heights kept.
    public init(limit: Int = 500) {
        self.limit = limit
    }

    /// The height measured earlier for a document, if any.
    ///
    /// - Parameter key: The message and document.
    /// - Returns: The height in points, or `nil`.
    public func height(for key: Key) -> CGFloat? {
        heights[key]
    }

    /// Remember a measured height.
    ///
    /// - Parameters:
    ///   - height: The height in points.
    ///   - key: The message and document.
    public func store(_ height: CGFloat, for key: Key) {
        if heights[key] == nil {
            order.append(key)
            if order.count > limit {
                heights[order.removeFirst()] = nil
            }
        }
        heights[key] = height
    }
}

/// How a message body is laid out while it loads and once it is measured.
///
/// The web view has to be collapsed to 1 pt to be measured (see
/// `MessageWebView`). This keeps that collapse out of the layout: the body
/// keeps a reserved height while the web view is 1 pt tall, and the web view
/// takes its real height once that is known.
public struct BodyLayout: Equatable, Sendable {
    /// Height reserved before anything is known about a message.
    public static let placeholderHeight: CGFloat = 120
    /// Heights at or below this are the measuring collapse, not a result.
    public static let collapsedHeight: CGFloat = 1.5

    /// The height the web view itself is given (1 pt while measuring).
    public var webHeight: CGFloat
    /// The height the body takes in the layout.
    public var shownHeight: CGFloat
    /// Whether the body has been measured and may be shown.
    public var isReady: Bool

    /// The layout for a body that is about to load.
    ///
    /// - Parameter cachedHeight: The height from an earlier visit, if known.
    public init(cachedHeight: CGFloat?) {
        webHeight = 1
        shownHeight = cachedHeight ?? BodyLayout.placeholderHeight
        isReady = false
    }

    /// Take a height reported by the web view.
    ///
    /// - Parameter height: 1 while the view should collapse for measuring,
    ///   otherwise the measured content height.
    /// - Returns: The measured height to remember, or `nil` for a collapse.
    public mutating func report(_ height: CGFloat) -> CGFloat? {
        webHeight = height
        guard height > BodyLayout.collapsedHeight else {
            // Measuring: the reserved height stays, so nothing jumps.
            return nil
        }
        shownHeight = height
        isReady = true
        return height
    }
}

/// A message body sized to its content without the layout jumping while it loads.
struct FittedMessageBody: View {
    /// The sanitized HTML document.
    let document: String
    /// The message it belongs to.
    let messageID: UInt64
    /// Loads inline images.
    let loader: CIDSchemeHandler.Loader

    /// The current layout.
    @State private var layout: BodyLayout
    /// Whether loading has taken long enough to show an indicator.
    @State private var showsIndicator: Bool = false

    /// Create the body view, reserving the height known from an earlier visit.
    ///
    /// - Parameters:
    ///   - document: The sanitized HTML document.
    ///   - messageID: The message.
    ///   - loader: Loads inline images.
    init(document: String, messageID: UInt64, loader: @escaping CIDSchemeHandler.Loader) {
        self.document = document
        self.messageID = messageID
        self.loader = loader
        let cached: CGFloat? = BodyHeightCache.shared.height(for: BodyHeightCache.Key(messageID: messageID, document: document))
        _layout = State(initialValue: BodyLayout(cachedHeight: cached))
    }

    /// The web view inside its reserved space; it takes its height once measured.
    var body: some View {
        ZStack(alignment: .top) {
            MessageWebView(
                document: document,
                messageID: messageID,
                loader: loader,
                onContentHeight: { height in
                    if let measured: CGFloat = layout.report(height) {
                        BodyHeightCache.shared.store(measured, for: BodyHeightCache.Key(messageID: messageID, document: document))
                    }
                }
            )
            .frame(maxWidth: .infinity)
            // At 1 pt while measuring the web view shows nothing, so it needs no hiding.
            .frame(height: layout.webHeight)
            if !layout.isReady && showsIndicator {
                ProgressView()
                    .controlSize(.small)
                    .padding(.top, 24)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: layout.shownHeight, alignment: .top)
        .clipped()
        .task(id: document) {
            // Only slow loads get an indicator; most bodies are ready sooner.
            showsIndicator = false
            try? await Task.sleep(for: .milliseconds(300))
            showsIndicator = true
        }
    }
}
