import CoreGraphics

/// What the reading pane remembers between layout passes to keep the message
/// `n`/`p` focused in view. A plain object held in `@State`: its frequent
/// updates (every scroll moves the header) never redraw the pane.
@MainActor
final class FocusScrollTracker {
    /// The focused message's header in the visible area, as last laid out.
    var header: FocusHeaderFrame?
    /// The visible area's height, as last laid out.
    var viewportHeight: CGFloat = 0
    /// The height of everything inside the scroll view, as last laid out.
    var contentHeight: CGFloat = 0
    /// The message `n`/`p` just focused, while its header is kept in view as
    /// bodies load and change height; `nil` once the layout settled.
    var pendingID: UInt64?
    /// Bumped with every layout change while `pendingID` is set; the pending
    /// focus ends when it stays unchanged for a while.
    var generation: Int = 0
    /// Set while a just-opened quick reply is kept fully in view as it
    /// finishes laying out (recipients, attachments and the editor arrive in
    /// steps and make it taller); cleared once the layout settled.
    var quickReplyOpening: Bool = false
    /// Bumped with every layout change while `quickReplyOpening` is set.
    var quickReplyGeneration: Int = 0
    /// Where the quick reply lies in the visible area, as last laid out (every
    /// scroll moves it); what its growth and a change of its text are checked
    /// against.
    var quickReplyFrame: QuickReplyFrame?
}
