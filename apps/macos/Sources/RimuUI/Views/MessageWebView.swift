import AppKit
import RimuCore
import SwiftUI
import WebKit

/// Shows a rendered message document in a locked-down `WKWebView`.
///
/// JavaScript is off, storage is non-persistent, every navigation other than
/// the app's own `loadHTMLString` is cancelled (clicked web and mail links open
/// in the system), and `rimu-cid:` images come from the core.
///
/// With `onContentHeight` set, the view reports the document's height so the
/// caller can size it to its content (the reading pane's card hugs the
/// message). The height comes from `ContentHeight` (WebKit's PDF export), not
/// from JavaScript. Fitted views pass scroll-wheel events up to the enclosing
/// scroll view.
///
/// A fitted view also shrinks mail that is laid out wider than the view (a
/// table with a fixed width) so that it fits: before the height is measured,
/// the same export gives the content's width at page zoom 1, and `BodyFit`
/// turns the two widths into a page zoom from 0.6 to 1. Mail too wide even
/// at 0.6 stays at 0.6 and scrolls sideways (a sideways scroll gesture goes
/// to the page, every other one to the enclosing scroll view). The fit is
/// worked out again whenever the height is measured again: after a load and
/// after the view's width changed.
///
/// With `onLinkHover` set, the app's `LinkHoverScript` (an isolated-world
/// user script; the page's own JavaScript stays off) reports the link under
/// the pointer or keyboard focus, for the link destination label.
///
/// The app's `QuoteToggleScript` (run the same way) reports when a folded
/// quote is opened or closed by its three-dot button; a fitted view then
/// takes its new height at once, without being collapsed and measured again
/// (that happens only when the script could not tell the change).
///
/// With `darkenedPane` set, the app's `DarkenScript` (run the same way)
/// remaps a light-only mail's colours to dark ones after each load, before
/// the document counts as finished: a fitted view is still collapsed for
/// measuring then, so the light version is never seen.
///
/// With `find` set, the body's words can be found from the bar over the pane:
/// once its document has loaded the coordinator announces itself there
/// (`MessageWebView+Find`), and `FindScript` (run the same way) marks the matches.
///
/// The context menu's "Open Image in New Window" and "Download Image" are
/// carried out by `imageActions` (see `ImageMenuController`): the image opens
/// in its default app or is saved to Downloads.
///
/// The web view itself is not built here: it is borrowed from `pool`
/// (`MessageWebViewPool`) as a kit and given back when this view goes away,
/// so a kit shows one message after another. What belongs to one message
/// (what is loaded, the measuring, the callbacks) is kept in the
/// `Coordinator`, which is new for every message and lets go of the kit
/// before it is given back.
struct MessageWebView: NSViewRepresentable {
    /// The sanitized HTML document from the core.
    let document: String
    /// The message the document belongs to (for inline images); `nil` for a
    /// compose preview, whose `rimu-cid:` requests are answered "not found".
    let messageID: UInt64?
    /// Loads inline images off the main thread.
    let loader: CIDSchemeHandler.Loader
    /// Receives the content height; `nil` for a view that scrolls by itself.
    var onContentHeight: (@MainActor (CGFloat) -> Void)?
    /// Whether the page renders with the light colour scheme whatever the
    /// app's appearance (a body on the paper card), so `prefers-color-scheme`
    /// resolves to light and blocked-image placeholders use light tokens.
    var lightScheme: Bool = false
    /// The surface the page is drawn on, whose colour the page takes
    /// (`PageBackground`); the paper card when `lightScheme` is set.
    var surface: PageSurface = .pane
    /// The colour of the surface under a light-only body that is darkened
    /// (`BodyTreatment.darkened`): `DarkenScript` runs after every load and
    /// maps the mail's white to it. `nil` leaves the document as it is.
    var darkenedPane: ThemeColor?
    /// The active theme, read when the view is built so the parent re-renders
    /// on a theme change; its colours reach the page through `ThemeStyle`.
    var theme: Theme = ActiveTheme.shared.theme
    /// The reader's font and text size (Settings › Reading), read when the
    /// view is built so the parent re-renders when they change; they reach
    /// the page through `ReadingStyle`.
    var reading: ReadingStyle = ActiveReadingStyle.shared.style
    /// Receives the address of the link under the pointer or keyboard focus
    /// (`nil` when there is none); `nil` installs no hover reporting (the
    /// compose preview).
    var onLinkHover: (@MainActor (String?) -> Void)?
    /// Receives the places of the folded quotes that are open, each time one
    /// is opened or closed; `nil` while they are as the document has them.
    var onOpenQuotes: (@MainActor ([Int]?) -> Void)?
    /// The find bar the message's words are found from; `nil` where there is none.
    var find: FindInMessageModel?
    /// Opens and saves images chosen from the context menu.
    var imageActions: MessageImageActions = .live
    /// Lends the web view and takes it back.
    var pool: MessageWebViewPool = .shared

    /// Create the coordinator on a kit taken from the pool: the kit's scheme
    /// handler gets this message's image loader, and its image menu sends
    /// its choices to `imageActions` with the message then shown.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The coordinator.
    func makeCoordinator() -> Coordinator {
        let kit: MessageWebViewKit = pool.take()
        let schemeHandler: CIDSchemeHandler = kit.schemeHandler
        let loader: CIDSchemeHandler.Loader = self.loader
        let actions: MessageImageActions = imageActions
        schemeHandler.loader = loader
        kit.imageMenu.onImage = { [weak schemeHandler] intent, url in
            let messageID: UInt64? = schemeHandler?.messageID
            Task { @MainActor in
                await actions.perform(intent, url: url, messageID: messageID, loader: loader)
            }
        }
        return Coordinator(kit: kit, pool: pool)
    }

    /// Hand out the kit's web view (built with the locked-down
    /// configuration and the scripts), pinned to the light appearance when
    /// `lightScheme` is set and reporting hovered links when `onLinkHover`
    /// is set.
    ///
    /// - Parameter context: Carries the coordinator.
    /// - Returns: The web view.
    func makeNSView(context: Context) -> FittingWebView {
        makeWebView(coordinator: context.coordinator)
    }

    /// What `makeNSView` does, for a coordinator from `makeCoordinator`.
    ///
    /// - Parameter coordinator: The coordinator, holding its kit.
    /// - Returns: The kit's web view, wired to the coordinator.
    func makeWebView(coordinator: Coordinator) -> FittingWebView {
        guard let kit: MessageWebViewKit = coordinator.kit else {
            preconditionFailure("makeCoordinator always borrows a kit")
        }
        kit.linkHover.onLinkHover = onLinkHover
        coordinator.linkHover = kit.linkHover
        coordinator.quoteToggle = kit.quoteToggle
        let webView: FittingWebView = kit.webView
        webView.appearance = Self.schemeAppearance(lightScheme: lightScheme)
        coordinator.attach(webView)
        return webView
    }

    /// Pin the colour scheme (`lightScheme`), pass on the hover callback,
    /// and load the document, with the theme's and the reading style's
    /// preludes, when it, the theme, the font or text size, the message or
    /// the darkening changed.
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - context: Carries the coordinator.
    func updateNSView(_ webView: FittingWebView, context: Context) {
        update(webView, coordinator: context.coordinator)
    }

    /// What `updateNSView` does.
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - coordinator: Its coordinator.
    func update(_ webView: FittingWebView, coordinator: Coordinator) {
        let appearance: NSAppearance? = Self.schemeAppearance(lightScheme: lightScheme)
        if webView.appearance?.name != appearance?.name {
            webView.appearance = appearance
        }
        // The kit's web view is lent from one message to the next, so the label is set each time.
        webView.setAccessibilityLabel(Self.accessibilityLabel)
        coordinator.onContentHeight = onContentHeight
        coordinator.onOpenQuotes = onOpenQuotes
        coordinator.linkHover?.onLinkHover = onLinkHover
        coordinator.find = find
        webView.passesScrollToParent = onContentHeight != nil
        webView.pageColor = pageColor
        let themed: String = ThemeStyle.inject(
            ThemeStyle.style(for: theme, onPaper: lightScheme) + pageStyle + reading.style, into: document)
        coordinator.load(document: themed, messageID: messageID, darkenedPane: darkenedPane, into: webView)
    }

    /// The style that names the colour under the page; empty for a page that
    /// is darkened, which `DarkenScript` paints.
    private var pageStyle: String {
        guard darkenedPane == nil else {
            return ""
        }
        return PageBackground.style(for: lightScheme ? .paper : surface, theme: theme)
    }

    /// The colour the page has once it is painted, for the web view itself.
    private var pageColor: PageColor {
        if let darkenedPane {
            return PageColor(light: darkenedPane, dark: darkenedPane)
        }
        let surface: PageSurface = lightScheme ? .paper : surface
        return PageColor(light: surface.color(in: theme.light), dark: surface.color(in: theme.dark))
    }

    /// What VoiceOver calls the web view (the sender is not known here).
    static let accessibilityLabel: String = "Message body"

    /// The appearance the web view is pinned to.
    ///
    /// - Parameter lightScheme: Whether the page must render light.
    /// - Returns: Aqua for a light page, else `nil` to follow the window.
    static func schemeAppearance(lightScheme: Bool) -> NSAppearance? {
        lightScheme ? NSAppearance(named: .aqua) : nil
    }

    /// When the view goes away: tell the hover callback nothing is hovered
    /// any more, let the coordinator go of the web view and give the kit
    /// back to the pool, which stops the load and cleans the kit.
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - coordinator: The coordinator.
    static func dismantleNSView(_ webView: FittingWebView, coordinator: Coordinator) {
        coordinator.linkHover?.onLinkHover?(nil)
        coordinator.release()
    }

    /// A web view that reports width changes, can hand scrolling to its
    /// parent, lets its context menu be adapted, and is never a drop target: a message or preview is not
    /// something to drop on, and in compose a file dropped on the preview
    /// must reach the window, which attaches it.
    final class FittingWebView: WKWebView {
        /// Take no drags: WebKit's own registration is ignored.
        ///
        /// - Parameter newTypes: The types WebKit asks for.
        override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

        /// The colour of the page shown. WebKit fills its view with a white
        /// or grey of its own, which shows for a moment where the page is not
        /// painted yet (the view grew); `updateLayer` puts this in its place.
        var pageColor: PageColor? {
            didSet {
                if pageColor != oldValue {
                    needsDisplay = true
                }
            }
        }

        /// Fill the view behind the page with the page's colour (called by AppKit).
        override func updateLayer() {
            super.updateLayer()
            if let pageColor {
                layer?.backgroundColor = pageColor.cgColor(in: effectiveAppearance)
            }
        }

        /// Called after every size change, with whether the width changed.
        var onSizeChange: (@MainActor (_ widthChanged: Bool) -> Void)?
        /// Called after the view was put into a window or taken out of one.
        var onWindowChange: (@MainActor () -> Void)?
        /// Whether scroll-wheel events go to the enclosing scroll view.
        var passesScrollToParent: Bool = false
        /// Whether the page is wider than a fitted view even at its smallest
        /// scale (`BodyFit.scrollsSideways`), so that sideways scroll
        /// gestures scroll the page instead of going to the parent.
        var scrollsSideways: Bool = false
        /// Sends each scroll gesture one way while `scrollsSideways` is set.
        private var sidewaysLatch: SidewaysScrollLatch = SidewaysScrollLatch()
        /// Called with the context menu before it shows, to change it in place.
        var onWillOpenMenu: (@MainActor (NSMenu) -> Void)?

        /// Put back what a message set on the view, before the view is
        /// handed to another message: no size callback, scrolling as in a
        /// new view, shown and opaque.
        func resetForReuse() {
            onSizeChange = nil
            onWindowChange = nil
            pageColor = nil
            passesScrollToParent = false
            scrollsSideways = false
            sidewaysLatch = SidewaysScrollLatch()
            isHidden = false
            alphaValue = 1
        }

        /// Let the menu be adapted before it shows (called by AppKit).
        ///
        /// - Parameters:
        ///   - menu: WebKit's context menu.
        ///   - event: The click that opens it.
        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
            super.willOpenMenu(menu, with: event)
            onWillOpenMenu?(menu)
        }

        /// Report the move into or out of a window (called by AppKit).
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?()
        }

        /// Report size changes.
        ///
        /// - Parameter newSize: The new size.
        override func setFrameSize(_ newSize: NSSize) {
            let widthChanged: Bool = abs(newSize.width - frame.width) > 0.5
            super.setFrameSize(newSize)
            onSizeChange?(widthChanged)
        }

        /// Scroll the enclosing scroll view when fitted, else scroll the
        /// page. A fitted page that scrolls sideways takes the gestures that
        /// start sideways itself.
        ///
        /// - Parameter event: The scroll event.
        override func scrollWheel(with event: NSEvent) {
            guard passesScrollToParent, let next = nextResponder else {
                super.scrollWheel(with: event)
                return
            }
            if scrollsSideways, takesSideways(event) {
                super.scrollWheel(with: event)
            } else {
                next.scrollWheel(with: event)
            }
        }

        /// Whether a scroll event belongs to a gesture that scrolls the page
        /// sideways (see `SidewaysScrollLatch`).
        ///
        /// - Parameter event: The scroll event.
        /// - Returns: Whether the page takes the event.
        private func takesSideways(_ event: NSEvent) -> Bool {
            let startsGesture: Bool =
                event.phase.contains(.began) || event.phase.contains(.mayBegin)
                || (event.phase.isEmpty && event.momentumPhase.isEmpty)
            return sidewaysLatch.takes(
                deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY, startsGesture: startsGesture)
        }
    }

    /// Keeps the handler, the guard, what was last loaded and the measuring state.
    ///
    /// Measuring: WebKit's export never reports less than the view's height,
    /// so before each measurement the view is collapsed to 1 pt (by reporting
    /// 1), and the measurement runs once the collapse is laid out. A
    /// measurement first fits the page to the view's width (`fit`), so the
    /// height reported is the height at the page zoom the body is shown at.
    ///
    /// A coordinator serves one message. When its view goes away it lets go
    /// of the web view (`detach`), and work it started before that (the
    /// darkening, the lifting of pictures, a measurement, the wait after a
    /// width change) does nothing to the view any more: the view may be
    /// showing another message by then.
    @MainActor
    final class Coordinator {
        /// The view height while measuring.
        static let collapsedHeight: CGFloat = 1

        /// How long a document may take to load and be measured before it
        /// is shown as far as it got (`outOfPatience`).
        var patience: Duration = .seconds(3)

        /// Serves `rimu-cid:` images.
        let schemeHandler: CIDSchemeHandler
        /// Applies the navigation policy.
        let navigationGuard: NavigationGuard
        /// Makes the context menu's image items work; also the UI delegate.
        let imageMenu: ImageMenuController
        /// Receives content heights.
        var onContentHeight: (@MainActor (CGFloat) -> Void)?
        /// The link hover script's handler, when hover reporting is on.
        var linkHover: LinkHoverMessageHandler?
        /// The quote toggle script's handler.
        var quoteToggle: QuoteToggleMessageHandler? {
            didSet { quoteToggle?.onToggle = { [weak self] report in self?.quoteToggled(report) } }
        }
        /// Receives the places of the quotes that are open.
        var onOpenQuotes: (@MainActor ([Int]?) -> Void)?
        /// The find bar this body's words are found from, if any.
        weak var find: FindInMessageModel?
        /// The current match, to be scrolled to again once the view has its
        /// new height (a folded quote was opened for it).
        var matchToReveal: CGRect?
        /// The height last reported for the current document, once measured.
        private var measuredHeight: CGFloat?
        /// Lifts the dark pictures of a darkened document.
        var imageLifter: ImageLifter = .shared
        /// The message id and document last loaded, and the pane colour it
        /// is darkened onto (`nil` for a document shown as it is).
        private(set) var loaded: (messageID: UInt64?, document: String, darkenedPane: ThemeColor?)?
        /// Counts loads, so work started for an earlier load can tell it is stale.
        private var generation: Int = 0
        /// Whether the current document finished loading (and, when it is
        /// darkened, the script has run).
        private(set) var finished: Bool = false {
            didSet {
                if finished {
                    showsDocument = true
                    webView?.alphaValue = 1
                }
                announceToFind(finished: finished, before: oldValue)
            }
        }
        /// Whether a document was shown here already.
        private var showsDocument: Bool = false
        /// Whether the work that follows a load's end has started for the
        /// current document (`finishLoad`).
        private var finishing: Bool = false
        /// Whether a height was reported for the current document.
        private var reportedHeight: Bool = false
        /// Ends the wait for a document that takes too long (`outOfPatience`).
        private var patienceTask: Task<Void, Never>?
        /// Whether a measurement is due.
        private var needsMeasure: Bool = false
        /// The debounced re-measure after width changes.
        private var widthTask: Task<Void, Never>?
        /// The web view.
        private(set) weak var webView: FittingWebView?
        /// The navigation of the document last loaded; only its finish counts.
        private var navigation: WKNavigation?
        /// Whether the coordinator let go of the web view (`detach`).
        private(set) var isDetached: Bool = false
        /// Whether a document loaded here was allowed remote content; the
        /// web view is then not handed to another message.
        private(set) var allowedRemoteContent: Bool = false
        /// The kit the web view comes from, until it is given back; `nil`
        /// for a coordinator built on its own parts.
        private(set) var kit: MessageWebViewKit?
        /// Where the kit goes back to.
        private let pool: MessageWebViewPool?

        /// Create a coordinator on its own parts.
        ///
        /// - Parameters:
        ///   - schemeHandler: The inline image handler.
        ///   - navigationGuard: The navigation delegate.
        ///   - imageMenu: The context menu controller and UI delegate.
        init(schemeHandler: CIDSchemeHandler, navigationGuard: NavigationGuard, imageMenu: ImageMenuController) {
            self.schemeHandler = schemeHandler
            self.navigationGuard = navigationGuard
            self.imageMenu = imageMenu
            self.kit = nil
            self.pool = nil
        }

        /// Create a coordinator on a kit's parts.
        ///
        /// - Parameters:
        ///   - kit: A kit taken from the pool.
        ///   - pool: The pool the kit goes back to in `release`.
        init(kit: MessageWebViewKit, pool: MessageWebViewPool) {
            self.schemeHandler = kit.schemeHandler
            self.navigationGuard = kit.navigationGuard
            self.imageMenu = kit.imageMenu
            self.kit = kit
            self.pool = pool
        }

        /// Wire the web view's callbacks to this coordinator.
        ///
        /// - Parameter webView: The web view.
        func attach(_ webView: FittingWebView) {
            self.webView = webView
            navigationGuard.onFinish = { [weak self] _ in
                self?.didFinishLoading()
            }
            webView.onSizeChange = { [weak self] widthChanged in
                self?.revealMatchAfterResize()
                if widthChanged {
                    self?.widthChanged()
                } else {
                    self?.measureIfReady()
                }
            }
            webView.onWindowChange = { [weak self] in
                self?.measureIfReady()
            }
        }

        /// Let go of the web view: no callback of the view or its parts
        /// reaches this coordinator any more, nothing is reported to the
        /// caller, and work already started for the document shown is
        /// dropped when it comes back. The web view itself is left to
        /// whoever has it next.
        func detach() {
            guard !isDetached else {
                // The web view may be another message's by now.
                return
            }
            isDetached = true
            generation += 1
            widthTask?.cancel()
            widthTask = nil
            patienceTask?.cancel()
            patienceTask = nil
            onContentHeight = nil
            finished = false
            find = nil
            loaded = nil
            navigation = nil
            finishing = false
            reportedHeight = false
            needsMeasure = false
            measuredHeight = nil
            navigationGuard.onFinish = nil
            webView?.onSizeChange = nil
            webView?.onWindowChange = nil
            webView = nil
            quoteToggle?.onToggle = nil
            quoteToggle = nil
            onOpenQuotes?(nil)
            onOpenQuotes = nil
            linkHover = nil
        }

        /// Let go of the web view and give the kit back to its pool. Does
        /// nothing the second time.
        func release() {
            detach()
            if let kit, let pool {
                self.kit = nil
                pool.giveBack(kit, reusable: !allowedRemoteContent)
            }
        }

        /// Load a document unless it is already shown the same way.
        ///
        /// - Parameters:
        ///   - document: The HTML document.
        ///   - messageID: Its message.
        ///   - darkenedPane: The pane colour to darken the document onto
        ///     once it has loaded; `nil` shows it as it is.
        ///   - webView: The web view to load into.
        func load(document: String, messageID: UInt64?, darkenedPane: ThemeColor? = nil, into webView: WKWebView) {
            guard !isDetached else {
                return
            }
            if let loaded, loaded.messageID == messageID, loaded.document == document, loaded.darkenedPane == darkenedPane {
                return
            }
            finished = false
            loaded = (messageID, document, darkenedPane)
            onOpenQuotes?(nil)
            if MessageWebViewPool.mayReachTheNetwork(document) {
                allowedRemoteContent = true
            }
            generation += 1
            finishing = false
            reportedHeight = false
            measuredHeight = nil
            startPatience()
            // Until the page has its colours the web view would show WebKit's
            // own white or grey. A preview that shows a page keeps showing it.
            if onContentHeight != nil || !showsDocument {
                webView.alphaValue = 0
            }
            schemeHandler.messageID = messageID
            navigationGuard.expectInitialLoad()
            // The new document starts unscaled; its own fit comes with its measurement.
            Self.apply(.natural, to: webView)
            requestMeasurement()
            navigation = webView.loadHTMLString(document, baseURL: nil)
        }

        /// Take a finished load: darken the document first when it is to be
        /// darkened, then let it be measured; its dark pictures are lifted
        /// after that, in the background. A load that was replaced meanwhile
        /// is dropped, and so is the finish of any load but the last one
        /// started here (a late finish of an earlier document, or of the
        /// empty document a reused view held).
        private func didFinishLoading() {
            guard !isDetached, loaded != nil else {
                return
            }
            if let navigation, navigationGuard.lastFinishedNavigation !== navigation {
                return
            }
            if finishing {
                // Shown early (`outOfPatience`): what arrived since may have changed its height.
                finishLateLoad()
                return
            }
            finishLoad()
        }

        /// Take the finish of a load that was treated as finished early. When
        /// nothing of the document had arrived by then, the darkening ran in
        /// the page before it, so it runs now; then the body is measured again.
        private func finishLateLoad() {
            guard let pane = loaded?.darkenedPane, let webView else {
                if finished {
                    requestMeasurement()
                }
                return
            }
            let generation: Int = self.generation
            Task { @MainActor [weak self, weak webView] in
                guard let self, self.generation == generation, let webView else {
                    return
                }
                let summary: DarkenScript.Summary? = await DarkenScript.runIfMissing(in: webView, pane: pane)
                guard self.generation == generation else {
                    return
                }
                if self.finished {
                    self.requestMeasurement()
                }
                if let candidates = summary?.candidates, !candidates.isEmpty {
                    self.lift(candidates, generation: generation)
                }
            }
        }

        /// Do what follows the end of a load: darken the document when it is
        /// to be darkened, then let it be measured and lift its dark pictures.
        private func finishLoad() {
            finishing = true
            guard let pane = loaded?.darkenedPane, let webView else {
                finished = true
                measureIfReady()
                return
            }
            let generation: Int = self.generation
            Task { @MainActor [weak self, weak webView] in
                guard let self, self.generation == generation, let webView else {
                    return
                }
                let summary: DarkenScript.Summary? = await DarkenScript.run(in: webView, pane: pane)
                guard self.generation == generation else {
                    return
                }
                self.finished = true
                self.measureIfReady()
                if let candidates = summary?.candidates, !candidates.isEmpty {
                    self.lift(candidates, generation: generation)
                }
            }
        }

        /// Start the wait that ends in `outOfPatience` for the document
        /// being loaded. Only a view whose height is wanted waits.
        private func startPatience() {
            patienceTask?.cancel()
            patienceTask = nil
            guard onContentHeight != nil else {
                return
            }
            let generation: Int = self.generation
            let patience: Duration = self.patience
            patienceTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: patience)
                } catch {
                    return
                }
                self?.outOfPatience(generation: generation)
            }
        }

        /// Stop waiting for a document that has no height yet: one still
        /// loading (a remote picture that does not come) is treated as
        /// loaded and shown as far as it got, and is measured again when the
        /// load does end; one whose measurement did not come back is
        /// measured again.
        ///
        /// - Parameter generation: The load the wait was started for.
        private func outOfPatience(generation: Int) {
            guard self.generation == generation, !isDetached, !reportedHeight else {
                return
            }
            if finished {
                requestMeasurement()
            } else if !finishing {
                finishLoad()
            }
        }

        /// Lift the dark pictures the darken script named and put each in
        /// place as it is ready. The lifted picture has the same pixel
        /// size, so the layout and the measured height stay. Remote
        /// pictures are fetched only when the document shown allows remote
        /// images; nothing is put into a document loaded later.
        ///
        /// - Parameters:
        ///   - candidates: The pictures the script named.
        ///   - generation: The load they belong to.
        private func lift(_ candidates: [DarkenScript.Candidate], generation: Int) {
            guard let document = loaded?.document else {
                return
            }
            let allowsRemote: Bool = ImageLifter.allowsRemoteImages(in: document)
            let lifter: ImageLifter = imageLifter
            Task { @MainActor [weak self, weak webView] in
                for candidate in candidates.prefix(ImageLifter.maxCandidates) {
                    guard self?.generation == generation else {
                        return
                    }
                    let dataURL: String? = await lifter.dataURL(for: candidate.source, allowsRemote: allowsRemote) { [weak self] url in
                        await self?.inlineImage(for: url, generation: generation)
                    }
                    guard let self, self.generation == generation, let webView else {
                        return
                    }
                    if let dataURL {
                        await DarkenScript.setLifted(index: candidate.index, dataURL: dataURL, in: webView)
                    }
                }
            }
        }

        /// Load an inline image for the lifting of a document's pictures,
        /// as long as that document is still the one shown here: the scheme
        /// handler serves whatever message its web view shows now.
        ///
        /// - Parameters:
        ///   - url: A `rimu-cid:` URL from the document.
        ///   - generation: The load the picture belongs to.
        /// - Returns: The image, or `nil` when there is none or the load
        ///   was replaced or let go of.
        private func inlineImage(for url: URL, generation: Int) async -> InlineImage? {
            guard self.generation == generation else {
                return nil
            }
            return await schemeHandler.image(for: url)
        }

        /// After the width settles, collapse and measure again.
        private func widthChanged() {
            guard onContentHeight != nil else {
                return
            }
            if needsMeasure {
                measureIfReady()
                return
            }
            widthTask?.cancel()
            widthTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(200))
                } catch {
                    return
                }
                self?.requestMeasurement()
            }
        }

        /// Ask the caller to collapse the view, then measure once that is laid out.
        private func requestMeasurement() {
            guard let onContentHeight else {
                return
            }
            needsMeasure = true
            // Reported asynchronously: this can run during a SwiftUI view update.
            Task { @MainActor [weak self] in
                guard let self, !self.isDetached else {
                    return
                }
                onContentHeight(Coordinator.collapsedHeight)
                self.measureIfReady()
            }
        }

        /// Measure when the document finished loading and the view is
        /// collapsed, in its window and has a width. A view taken from the
        /// pool can finish loading before it is laid out; measured then, at
        /// no width, a document comes out far too tall.
        private func measureIfReady() {
            guard needsMeasure, finished, let webView, let onContentHeight,
                webView.frame.height <= Coordinator.collapsedHeight + 0.5,
                webView.window != nil, webView.frame.width >= 1
            else {
                return
            }
            needsMeasure = false
            let document: String? = loaded?.document
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView, self.loaded?.document == document, !self.needsMeasure else {
                    return
                }
                let height: CGFloat? = await self.fit(webView) { [weak self] in
                    self?.loaded?.document == document && self?.needsMeasure == false
                }
                guard self.loaded?.document == document, !self.needsMeasure else {
                    return
                }
                // A failed export falls back to a comfortable height.
                self.measuredHeight = height
                self.reportedHeight = true
                onContentHeight(height ?? 480)
            }
        }

        /// Take a folded quote's opening or closing: tell which quotes are
        /// open, and give a fitted view its new height from the change the
        /// script reported, or measure it again when the change is not known
        /// or no measurement stands.
        ///
        /// - Parameter report: What the script reported.
        private func quoteToggled(_ report: QuoteToggleScript.Report) {
            if finished {
                // Before that the report can be about the document shown before.
                onOpenQuotes?(report.openQuotes)
            }
            guard let onContentHeight, let webView else {
                return
            }
            guard finished, !needsMeasure, let change = report.change, let measuredHeight,
                let height = QuoteToggleScript.height(after: measuredHeight, change: change, pageZoom: webView.pageZoom)
            else {
                requestMeasurement()
                return
            }
            self.measuredHeight = height
            onContentHeight(height)
        }

        /// Fit the page to the view's width and measure its height.
        ///
        /// The page is first measured at page zoom 1. Content wider than the
        /// view is zoomed out (`BodyFit.fit`) and measured again, which gives
        /// the height at that zoom and tells whether it still overflows.
        ///
        /// - Parameters:
        ///   - webView: The collapsed web view, with its document loaded.
        ///   - isCurrent: Whether this measurement is still wanted; when it
        ///     is not, the page is left for the measurement that replaced it.
        /// - Returns: The content height at the page zoom now set, or `nil`
        ///   when the export failed or the measurement was replaced.
        private func fit(_ webView: FittingWebView, isCurrent: @MainActor () -> Bool) async -> CGFloat? {
            Self.apply(.natural, to: webView)
            guard let natural: CGSize = await ContentHeight.size(webView), isCurrent() else {
                return nil
            }
            let viewWidth: CGFloat = webView.bounds.width
            var fit: BodyFit = BodyFit.fit(contentWidth: natural.width, viewWidth: viewWidth)
            guard fit.scale < 1 else {
                return natural.height
            }
            Self.apply(fit, to: webView)
            let scaled: CGSize? = await ContentHeight.size(webView)
            guard isCurrent() else {
                return nil
            }
            guard let scaled else {
                return (natural.height * fit.scale).rounded(.up)
            }
            fit = fit.checked(scaledContentWidth: scaled.width, viewWidth: viewWidth)
            Self.apply(fit, to: webView)
            return scaled.height
        }

        /// Show a web view's page at a fit: its page zoom, and whether
        /// sideways scroll gestures scroll the page.
        ///
        /// - Parameters:
        ///   - fit: The fit.
        ///   - webView: The web view; one that is not a `FittingWebView` only
        ///     gets the page zoom.
        static func apply(_ fit: BodyFit, to webView: WKWebView) {
            if abs(webView.pageZoom - fit.scale) > 0.0001 {
                webView.pageZoom = fit.scale
            }
            (webView as? FittingWebView)?.scrollsSideways = fit.scrollsSideways
        }
    }
}
