import CoreGraphics

/// How a fitted message body is scaled so mail laid out wider than the
/// reading pane (a fixed-width table) is shown whole instead of cut off.
///
/// The scale is applied as the web view's page zoom, never above 1 and never
/// below `minimumScale`; mail that is still too wide at the smallest scale
/// keeps that scale and scrolls sideways.
public struct BodyFit: Equatable, Sendable {
    /// The smallest scale: below it the text is too small to read.
    public static let minimumScale: CGFloat = 0.6
    /// How much wider than the view the content may be and still count as
    /// fitting (rounding of the two measured widths).
    public static let tolerance: CGFloat = 1

    /// The page zoom to show the body at, from `minimumScale` to 1.
    public var scale: CGFloat
    /// Whether the body is wider than the view even at `scale`, so that it
    /// scrolls sideways.
    public var scrollsSideways: Bool

    /// The fit of a body shown as it is.
    public static let natural: BodyFit = BodyFit(scale: 1, scrollsSideways: false)

    /// Make a fit.
    ///
    /// - Parameters:
    ///   - scale: The page zoom.
    ///   - scrollsSideways: Whether the body scrolls sideways.
    public init(scale: CGFloat, scrollsSideways: Bool) {
        self.scale = scale
        self.scrollsSideways = scrollsSideways
    }

    /// The fit for content of a natural width in a view of a given width.
    ///
    /// - Parameters:
    ///   - contentWidth: How wide the document lays out at scale 1, in points.
    ///   - viewWidth: The web view's width, in points.
    /// - Returns: Scale 1 when the content fits (within `tolerance`) or a
    ///   width is zero, negative or not finite; else `viewWidth / contentWidth`;
    ///   or `minimumScale` with sideways scrolling when that ratio is smaller.
    public static func fit(contentWidth: CGFloat, viewWidth: CGFloat) -> BodyFit {
        guard contentWidth.isFinite, viewWidth.isFinite, contentWidth > 0, viewWidth > 0,
            contentWidth > viewWidth + tolerance
        else {
            return .natural
        }
        let ratio: CGFloat = viewWidth / contentWidth
        if ratio < minimumScale {
            return BodyFit(scale: minimumScale, scrollsSideways: true)
        }
        return BodyFit(scale: ratio, scrollsSideways: false)
    }

    /// Whether content measured at this fit's scale still overflows the view
    /// (mail whose width follows the viewport, such as `width:150%`, does not
    /// get narrower when zoomed out).
    ///
    /// - Parameters:
    ///   - scaledContentWidth: The content's width at `scale`, in points.
    ///   - viewWidth: The web view's width, in points.
    /// - Returns: The fit, with sideways scrolling switched on when the
    ///   content is still wider than the view.
    public func checked(scaledContentWidth: CGFloat, viewWidth: CGFloat) -> BodyFit {
        let overflows: Bool =
            scaledContentWidth.isFinite && viewWidth.isFinite && viewWidth > 0
            && scaledContentWidth > viewWidth + BodyFit.tolerance
        return BodyFit(scale: scale, scrollsSideways: scrollsSideways || overflows)
    }
}

/// Decides, per scroll gesture, whether a fitted body that scrolls sideways
/// takes the gesture itself or hands it to the enclosing scroll view.
///
/// A gesture goes one way for its whole length (its momentum included), so
/// the reading pane never gets half a gesture: it is sideways when its first
/// movement is more horizontal than vertical. A plain mouse wheel has no
/// gestures; each of its events is judged on its own.
public struct SidewaysScrollLatch: Equatable, Sendable {
    /// Whether the gesture in progress scrolls the body sideways.
    public private(set) var isSideways: Bool = false
    /// Whether the gesture in progress has moved yet, so its way is known.
    private var isDecided: Bool = false

    /// Make a latch with no gesture in progress.
    public init() {}

    /// Take one scroll event.
    ///
    /// - Parameters:
    ///   - deltaX: The event's horizontal movement.
    ///   - deltaY: The event's vertical movement.
    ///   - startsGesture: Whether the event begins a gesture, or belongs to
    ///     none (a plain mouse wheel).
    /// - Returns: Whether the body takes the event (`true`) or the enclosing
    ///   scroll view does (`false`). Events before the gesture's first
    ///   movement go to the enclosing scroll view.
    public mutating func takes(deltaX: CGFloat, deltaY: CGFloat, startsGesture: Bool) -> Bool {
        if startsGesture {
            isDecided = false
            isSideways = false
        }
        if !isDecided, deltaX != 0 || deltaY != 0 {
            isSideways = abs(deltaX) > abs(deltaY)
            isDecided = true
        }
        return isSideways
    }
}
