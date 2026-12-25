import AppKit
import WebKit

/// Find in message on a message web view: the coordinator is the body the
/// find bar searches, from the end of its document's load until the document
/// is replaced or the view goes away.
extension MessageWebView.Coordinator: FindableBody {
    /// See `FindableBody.markMatches(of:)`.
    ///
    /// - Parameter query: The words.
    /// - Returns: How many matches there are.
    func markMatches(of query: String) async -> Int {
        guard finished, let webView else {
            return 0
        }
        return await FindScript.search(for: query, in: webView)
    }

    /// See `FindableBody.showMatch(_:reveals:)`. When the match was in a
    /// folded quote, the view does not have its new height yet: the match is
    /// scrolled to again when it does.
    ///
    /// - Parameters:
    ///   - index: The match; `nil` leaves none current.
    ///   - reveals: Whether the pane scrolls to it.
    func showMatch(_ index: Int?, reveals: Bool) async {
        matchToReveal = nil
        guard finished, let webView, let place = await FindScript.show(index, in: webView), reveals, !isDetached else {
            return
        }
        let zoom: CGFloat = webView.pageZoom
        let rect: CGRect = place.rect.applying(CGAffineTransform(scaleX: zoom, y: zoom))
        if place.openedQuote {
            matchToReveal = rect
        }
        MatchScroll.reveal(rect, in: webView)
    }

    /// See `FindableBody.endFind()`.
    func endFind() async {
        matchToReveal = nil
        guard finished, let webView else {
            return
        }
        await FindScript.end(in: webView)
    }

    /// Tell the find bar that the document loaded, or that it goes.
    ///
    /// - Parameters:
    ///   - finished: Whether a loaded document is shown now.
    ///   - before: Whether one was.
    func announceToFind(finished: Bool, before: Bool) {
        guard finished != before, let find, let messageID = loaded?.messageID else {
            return
        }
        if finished {
            find.bodyIsReady(self, for: messageID)
        } else {
            matchToReveal = nil
            find.bodyIsGone(self, for: messageID)
        }
    }

    /// Scroll to the current match again once the pane is laid out with the
    /// view's new size, when its quote was opened for it.
    func revealMatchAfterResize() {
        guard let rect = matchToReveal, let webView, webView.frame.height >= rect.maxY else {
            return
        }
        matchToReveal = nil
        DispatchQueue.main.async { [weak webView] in
            if let webView {
                MatchScroll.reveal(rect, in: webView)
            }
        }
    }
}

/// Scrolls the reading pane to a match.
@MainActor
enum MatchScroll {
    /// The room kept between a match and the edges of what is visible.
    nonisolated static let margin: CGFloat = 24

    /// Where the pane has to scroll for a match to be visible.
    ///
    /// - Parameters:
    ///   - matchTop: The match's top in the pane's content.
    ///   - matchBottom: Its bottom.
    ///   - visibleTop: The top of what is visible.
    ///   - visibleHeight: The visible height.
    ///   - contentHeight: The content's height.
    ///   - topInset: How much of the visible area the pinned header covers at the top.
    /// - Returns: The new top of what is visible, with the match in the
    ///   middle below the header, or `nil` when the match shows already.
    nonisolated static func offset(
        matchTop: CGFloat, matchBottom: CGFloat, visibleTop: CGFloat, visibleHeight: CGFloat, contentHeight: CGFloat,
        topInset: CGFloat
    ) -> CGFloat? {
        // At the very top there is no pinned header.
        let firstShown: CGFloat = visibleTop <= 0 ? visibleTop : visibleTop + topInset + margin
        if matchTop >= firstShown, matchBottom <= visibleTop + visibleHeight - margin {
            return nil
        }
        let middle: CGFloat = (matchTop + matchBottom) / 2 - (visibleHeight + topInset) / 2
        let target: CGFloat = min(max(0, middle), max(0, contentHeight - visibleHeight))
        return abs(target - visibleTop) < 0.5 ? nil : target
    }

    /// Scroll the pane a web view is in so that part of it is visible; not
    /// animated, so Reduce Motion needs no special case.
    ///
    /// - Parameters:
    ///   - rect: The part, in the web view's coordinates (from its top).
    ///   - webView: The web view.
    static func reveal(_ rect: CGRect, in webView: NSView) {
        guard let scrollView = webView.enclosingScrollView, let content = scrollView.documentView else {
            return
        }
        let place: CGRect = webView.convert(rect, to: content)
        let visible: CGRect = scrollView.contentView.bounds
        guard
            let target = offset(
                matchTop: place.minY, matchBottom: place.maxY, visibleTop: visible.minY, visibleHeight: visible.height,
                contentHeight: content.frame.height, topInset: PinnedHeader.height)
        else {
            return
        }
        scrollView.contentView.scroll(to: CGPoint(x: visible.minX, y: target))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}
