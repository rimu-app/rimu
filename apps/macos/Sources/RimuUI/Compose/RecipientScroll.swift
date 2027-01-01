import AppKit
import SwiftUI

extension View {
    /// Keep this view in sight in the scroll view around it, if there is one:
    /// once it becomes the one that counts, when what it stands for changes,
    /// and when the scroll view gets another height. Once the user scrolls,
    /// the rows stay there until one of the first two happens again.
    ///
    /// - Parameters:
    ///   - isCurrent: Whether it is the one to keep in sight.
    ///   - value: What it stands for.
    ///   - margin: How much above and below it shows too.
    /// - Returns: The view.
    func scrolledIntoView(while isCurrent: Bool, after value: some Hashable, margin: CGFloat) -> some View {
        background(ScrollIntoView(reason: isCurrent ? AnyHashable(value) : nil, margin: margin))
    }
}

/// The view behind one that is kept in sight.
private struct ScrollIntoView: NSViewRepresentable {
    /// What it is in sight for; `nil` while it need not be.
    let reason: AnyHashable?
    /// How much above and below it shows too.
    let margin: CGFloat

    /// Create the view.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The view.
    func makeNSView(context: Context) -> ScrollIntoViewView {
        ScrollIntoViewView()
    }

    /// Scroll to the view when there is a new reason to.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - context: Unused.
    func updateNSView(_ view: ScrollIntoViewView, context: Context) {
        view.margin = margin
        view.reason = reason
    }
}

/// Scrolls to itself.
final class ScrollIntoViewView: NSView {
    /// How much above and below it shows too.
    var margin: CGFloat = 0
    /// What it is in sight for; `nil` while it need not be.
    var reason: AnyHashable? {
        didSet {
            if reason != oldValue {
                hasUserScrolled = false
                scrollSoon()
            }
        }
    }

    /// Whether the user scrolled since the last new reason: the rows then stay where they are.
    private var hasUserScrolled: Bool = false

    /// Never take clicks.
    ///
    /// - Parameter point: The point.
    /// - Returns: Always `nil`.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Watch the height of the scroll view around it, and the user scrolling it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if window != nil, let scroll = enclosingScrollView {
            let clip: NSClipView = scroll.contentView
            clip.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(roomChanged(_:)), name: NSView.frameDidChangeNotification, object: clip)
            // Both come only when the user scrolls. The first comes at once,
            // before SwiftUI moves the rows, but not from every mouse.
            for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(userScrolled(_:)), name: name, object: scroll)
            }
        }
        scrollSoon()
    }

    /// The scroll view has another size.
    ///
    /// - Parameter notification: The notification.
    @objc private func roomChanged(_ notification: Notification) {
        scrollSoon()
    }

    /// The user scrolled the scroll view.
    ///
    /// - Parameter notification: The notification.
    @objc private func userScrolled(_ notification: Notification) {
        hasUserScrolled = true
    }

    /// Scroll on the next turn, when the change that is the reason is laid
    /// out, unless the user has scrolled by then.
    private func scrollSoon() {
        guard reason != nil, !hasUserScrolled else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, reason != nil, !hasUserScrolled, enclosingScrollView != nil else {
                return
            }
            scrollToVisible(bounds.insetBy(dx: 0, dy: -margin))
        }
    }
}

/// Behind the rows of addresses: scrolls them while recipients are dragged
/// near or past the top or the bottom of what shows, so that they can be
/// dropped in a row that does not.
struct RecipientDragScroll: NSViewRepresentable {
    /// The draft.
    let model: ComposeModel
    /// Whether its recipients are dragged.
    let isDragging: Bool

    /// Create the view.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The view.
    func makeNSView(context: Context) -> RecipientDragScrollView {
        RecipientDragScrollView()
    }

    /// Begin to scroll with a drag, and end with it.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - context: Unused.
    func updateNSView(_ view: RecipientDragScrollView, context: Context) {
        view.follow(isDragging ? model : nil)
    }

    /// End with the rows.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - coordinator: Unused.
    static func dismantleNSView(_ view: RecipientDragScrollView, coordinator: ()) {
        view.follow(nil)
    }
}

/// The view behind the rows that scrolls them during a drag.
final class RecipientDragScrollView: NSView {
    /// How near the edge the pointer scrolls.
    static let reach: CGFloat = 14
    /// How far it scrolls at a time.
    static let step: CGFloat = 4
    /// How long it waits in between.
    static let interval: Duration = .milliseconds(16)

    /// Scrolls while there is a drag.
    private var scrolling: Task<Void, Never>?
    /// Whether the last step moved the rows.
    private var moved: Bool = false

    /// Never take clicks.
    ///
    /// - Parameter point: The point.
    /// - Returns: Always `nil`.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Scroll for the drag of a draft's recipients from now on.
    ///
    /// - Parameter model: The draft; `nil` once nothing is dragged.
    func follow(_ model: ComposeModel?) {
        guard let model else {
            scrolling?.cancel()
            scrolling = nil
            return
        }
        guard scrolling == nil else {
            return
        }
        scrolling = Task { @MainActor [weak self, weak model] in
            while !Task.isCancelled {
                if let model {
                    self?.scroll(for: model)
                }
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    /// Scroll one step if the pointer is at an edge, and find what is under it now.
    ///
    /// - Parameter model: The draft.
    private func scroll(for model: ComposeModel) {
        guard let pointer = model.recipientDrag?.point, let clip = enclosingScrollView?.contentView,
            let rows = clip.documentView
        else {
            return
        }
        let shown: CGRect = clip.convert(clip.bounds, to: nil)
        let top: CGFloat = RecipientMouseView.fromTop(CGPoint(x: shown.minX, y: shown.maxY), in: window).y
        let wanted: CGFloat = clip.bounds.minY + Self.change(pointer: pointer.y - top, height: shown.height)
        let target: CGFloat = max(0, min(wanted, rows.frame.height - clip.bounds.height))
        if moved {
            // The rows moved under a pointer that may be at rest.
            model.dragRecipients(to: pointer)
        }
        moved = abs(target - clip.bounds.minY) > 0.1
        guard moved else {
            return
        }
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: target))
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Which way the rows scroll.
    ///
    /// - Parameters:
    ///   - pointer: The pointer, from the top of what shows.
    ///   - height: The height of what shows.
    /// - Returns: The step: back near or above the top, on near or under the bottom, 0 between.
    static func change(pointer: CGFloat, height: CGFloat) -> CGFloat {
        if pointer < min(reach, height / 3) {
            return -step
        }
        return pointer > height - min(reach, height / 3) ? step : 0
    }
}
