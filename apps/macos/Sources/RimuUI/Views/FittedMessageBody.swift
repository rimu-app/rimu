import SwiftUI

/// Remembers how tall message bodies turned out, so a message opened again
/// gets its space at once instead of growing after it loads.
@MainActor
public final class BodyHeightCache {
    /// The cache shared by the reading pane.
    public static let shared: BodyHeightCache = BodyHeightCache()

    /// What a height belongs to: a message, the exact document shown
    /// (loading remote content changes the document, and its height),
    /// whether it sits on the paper card (narrower, so a different height)
    /// and whether it is darkened (so that a switch to or from darkening
    /// starts a fresh layout where the key is a view's identity).
    public struct Key: Hashable, Sendable {
        /// The message.
        public let messageID: UInt64
        /// A hash of the rendered document.
        public let documentHash: Int
        /// Whether the body is shown on the paper card.
        public let onPaper: Bool
        /// Whether the body is darkened.
        public let darkened: Bool

        /// Make a key.
        ///
        /// - Parameters:
        ///   - messageID: The message.
        ///   - document: The rendered document.
        ///   - onPaper: Whether the body is shown on the paper card.
        ///   - darkened: Whether the body is darkened.
        public init(messageID: UInt64, document: String, onPaper: Bool = false, darkened: Bool = false) {
            self.messageID = messageID
            self.documentHash = document.hashValue
            self.onPaper = onPaper
            self.darkened = darkened
        }

        /// Make a key for a body shown with a treatment.
        ///
        /// - Parameters:
        ///   - messageID: The message.
        ///   - document: The rendered document.
        ///   - treatment: How the body is shown.
        public init(messageID: UInt64, document: String, treatment: BodyTreatment) {
            switch treatment {
            case .asIs:
                self.init(messageID: messageID, document: document)
            case .darkened:
                self.init(messageID: messageID, document: document, darkened: true)
            case .paper:
                self.init(messageID: messageID, document: document, onPaper: true)
            }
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

/// A message body sized to its content without the layout jumping while it
/// loads. On paper (`BodyTreatment.paper`) the web view renders with the
/// light colour scheme inside the `BodyPaperCard`; a darkened body
/// (`BodyTreatment.darkened`) sits straight on the pane and has its colours
/// remapped onto the pane's colour after it loads.
struct FittedMessageBody: View {
    /// The sanitized HTML document.
    let document: String
    /// The message it belongs to.
    let messageID: UInt64
    /// Loads inline images.
    let loader: CIDSchemeHandler.Loader
    /// How the body is shown (`BodyPaper.treatment`).
    let treatment: BodyTreatment
    /// Whether this view draws the paper card itself; `false` when the
    /// caller draws it around more than the body (`ForwardedOriginalCard`).
    let drawsCard: Bool
    /// Receives the link under the pointer or keyboard focus (`nil` for none).
    var onLinkHover: (@MainActor (String?) -> Void)?
    /// Receives the places of the folded quotes that are open, each time one
    /// is opened or closed; `nil` while they are as the document has them.
    var onOpenQuotes: (@MainActor ([Int]?) -> Void)?
    /// The find bar the body's words are found from, if any.
    let find: FindInMessageModel?
    /// Receives the body's height: the one known from an earlier visit when
    /// the view appears, then each measured one.
    var onHeight: (@MainActor (CGFloat) -> Void)?

    /// The current layout.
    @State private var layout: BodyLayout
    /// The appearance the body is drawn in (picks the pane colour a darkened body is mapped onto).
    @Environment(\.colorScheme) private var colorScheme: ColorScheme

    /// Create the body view, reserving the height known from an earlier visit.
    ///
    /// - Parameters:
    ///   - document: The sanitized HTML document.
    ///   - messageID: The message.
    ///   - loader: Loads inline images.
    ///   - treatment: How the body is shown.
    ///   - drawsCard: Whether this view draws that card itself.
    ///   - onLinkHover: Receives the hovered or focused link's address.
    ///   - onOpenQuotes: Receives which folded quotes are open.
    ///   - find: The find bar the body's words are found from, if any.
    ///   - onHeight: Receives the body's height once known.
    init(
        document: String, messageID: UInt64, loader: @escaping CIDSchemeHandler.Loader,
        treatment: BodyTreatment = .asIs, drawsCard: Bool = true, onLinkHover: (@MainActor (String?) -> Void)? = nil,
        onOpenQuotes: (@MainActor ([Int]?) -> Void)? = nil, find: FindInMessageModel? = nil,
        onHeight: (@MainActor (CGFloat) -> Void)? = nil
    ) {
        self.document = document
        self.messageID = messageID
        self.loader = loader
        self.treatment = treatment
        self.drawsCard = drawsCard
        self.onLinkHover = onLinkHover
        self.onOpenQuotes = onOpenQuotes
        self.find = find
        self.onHeight = onHeight
        let cached: CGFloat? = BodyHeightCache.shared.height(
            for: BodyHeightCache.Key(messageID: messageID, document: document, treatment: treatment))
        _layout = State(initialValue: BodyLayout(cachedHeight: cached))
    }

    /// The web view inside its reserved space (on the paper card when the
    /// treatment is `.paper`); it takes its height once measured.
    var body: some View {
        BodyPaperCard(isOn: onPaper && drawsCard) {
            fitted
        }
        .onAppear {
            if layout.isReady || layout.shownHeight != BodyLayout.placeholderHeight {
                onHeight?(layout.shownHeight)
            }
        }
    }

    /// Whether the body sits on the light paper card.
    private var onPaper: Bool {
        switch treatment {
        case .paper:
            return true
        case .asIs, .darkened:
            return false
        }
    }

    /// The pane colour a darkened body is mapped onto; `nil` for the other treatments.
    private var darkenedPane: ThemeColor? {
        switch treatment {
        case .darkened:
            return BodyPaper.paneColor(in: ActiveTheme.shared.theme.set(for: colorScheme == .dark ? .dark : .light))
        case .asIs, .paper:
            return nil
        }
    }

    /// The web view in its reserved space.
    private var fitted: some View {
        ZStack(alignment: .top) {
            MessageWebView(
                document: document,
                messageID: messageID,
                loader: loader,
                onContentHeight: { height in
                    if let measured: CGFloat = layout.report(height) {
                        BodyHeightCache.shared.store(
                            measured, for: BodyHeightCache.Key(messageID: messageID, document: document, treatment: treatment))
                        onHeight?(measured)
                    }
                },
                lightScheme: onPaper,
                darkenedPane: darkenedPane,
                onLinkHover: onLinkHover,
                onOpenQuotes: onOpenQuotes,
                find: find
            )
            .frame(maxWidth: .infinity)
            // At 1 pt while measuring the web view shows nothing, so it needs no hiding.
            .frame(height: layout.webHeight)
            if !layout.isReady {
                // Centred, 24 below the top of the body area, after 0.3 s.
                DelayedSpinner()
                    .padding(.top, 24)
                    .id(document)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: layout.shownHeight, alignment: .top)
        .clipped()
    }
}
