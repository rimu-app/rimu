import AppKit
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
/// The context menu's "Open Image in New Window" and "Download Image" are
/// carried out by `imageActions` (see `ImageMenuController`): the image opens
/// in its default app or is saved to Downloads.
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
    /// The colour of the surface under a light-only body that is darkened
    /// (`BodyTreatment.darkened`): `DarkenScript` runs after every load and
    /// maps the mail's white to it. `nil` leaves the document as it is.
    var darkenedPane: ThemeColor?
    /// The active theme, read when the view is built so the parent re-renders
    /// on a theme change; its colours reach the page through `ThemeStyle`.
    var theme: Theme = ActiveTheme.shared.theme
    /// Receives the address of the link under the pointer or keyboard focus
    /// (`nil` when there is none); `nil` installs no hover reporting (the
    /// compose preview).
    var onLinkHover: (@MainActor (String?) -> Void)?
    /// Opens and saves images chosen from the context menu.
    var imageActions: MessageImageActions = .live

    /// Create the coordinator holding the scheme handler, the navigation
    /// guard and the image menu, whose choices go to `imageActions` with the
    /// message then shown.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The coordinator.
    func makeCoordinator() -> Coordinator {
        let schemeHandler: CIDSchemeHandler = CIDSchemeHandler(loader: loader)
        let imageMenu: ImageMenuController = ImageMenuController()
        let loader: CIDSchemeHandler.Loader = self.loader
        let actions: MessageImageActions = imageActions
        imageMenu.onImage = { [weak schemeHandler] intent, url in
            let messageID: UInt64? = schemeHandler?.messageID
            Task { @MainActor in
                await actions.perform(intent, url: url, messageID: messageID, loader: loader)
            }
        }
        return Coordinator(schemeHandler: schemeHandler, navigationGuard: NavigationGuard(), imageMenu: imageMenu)
    }

    /// Create the web view with the locked-down configuration, pinned to the
    /// light appearance when `lightScheme` is set, with the link hover script
    /// when `onLinkHover` is set.
    ///
    /// - Parameter context: Carries the coordinator.
    /// - Returns: The web view.
    func makeNSView(context: Context) -> FittingWebView {
        let configuration: WKWebViewConfiguration =
            MessageWebViewConfiguration.make(schemeHandler: context.coordinator.schemeHandler)
        if onLinkHover != nil {
            let handler: LinkHoverMessageHandler = LinkHoverMessageHandler(onLinkHover: onLinkHover)
            LinkHoverScript.install(into: configuration, handler: handler)
            context.coordinator.linkHover = handler
        }
        let quoteToggle: QuoteToggleMessageHandler = QuoteToggleMessageHandler()
        QuoteToggleScript.install(into: configuration, handler: quoteToggle)
        context.coordinator.quoteToggle = quoteToggle
        let webView: FittingWebView = FittingWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator.navigationGuard
        let imageMenu: ImageMenuController = context.coordinator.imageMenu
        webView.uiDelegate = imageMenu
        webView.onWillOpenMenu = { [weak imageMenu] menu in imageMenu?.adapt(menu) }
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        Self.makeTransparent(webView)
        webView.appearance = Self.schemeAppearance(lightScheme: lightScheme)
        context.coordinator.attach(webView)
        return webView
    }

    /// Pin the colour scheme (`lightScheme`), pass on the hover callback,
    /// and load the document, with the theme's style prelude, when it, the
    /// theme, the message or the darkening changed.
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - context: Carries the coordinator.
    func updateNSView(_ webView: FittingWebView, context: Context) {
        let appearance: NSAppearance? = Self.schemeAppearance(lightScheme: lightScheme)
        if webView.appearance?.name != appearance?.name {
            webView.appearance = appearance
        }
        context.coordinator.onContentHeight = onContentHeight
        context.coordinator.linkHover?.onLinkHover = onLinkHover
        webView.passesScrollToParent = onContentHeight != nil
        let themed: String = ThemeStyle.inject(ThemeStyle.style(for: theme, onPaper: lightScheme), into: document)
        context.coordinator.load(document: themed, messageID: messageID, darkenedPane: darkenedPane, into: webView)
    }

    /// The appearance the web view is pinned to.
    ///
    /// - Parameter lightScheme: Whether the page must render light.
    /// - Returns: Aqua for a light page, else `nil` to follow the window.
    static func schemeAppearance(lightScheme: Bool) -> NSAppearance? {
        lightScheme ? NSAppearance(named: .aqua) : nil
    }

    /// Stop the web view painting its own background, so mail without its own
    /// colours sits on the card's colour in both appearances (the core's
    /// stylesheet makes `html` and `body` transparent and sets
    /// `color-scheme: light dark`, so un-styled text follows the appearance;
    /// mail that sets its own background keeps it).
    ///
    /// Uses WebKit's `drawsBackground` key, guarded so a WebKit without it
    /// simply keeps its default background.
    ///
    /// - Parameter webView: The web view.
    static func makeTransparent(_ webView: WKWebView) {
        // WebKit implements the `drawsBackground` key through `_setDrawsBackground:`.
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        }
        webView.underPageBackgroundColor = .clear
    }

    /// Stop loading, detach the delegate and remove the link hover handler
    /// (telling it nothing is hovered any more) when the view goes away.
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - coordinator: The coordinator.
    static func dismantleNSView(_ webView: FittingWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.onWillOpenMenu = nil
        webView.onSizeChange = nil
        QuoteToggleScript.uninstall(from: webView.configuration.userContentController)
        coordinator.quoteToggle?.onToggle = nil
        coordinator.quoteToggle = nil
        if let linkHover = coordinator.linkHover {
            LinkHoverScript.uninstall(from: webView.configuration.userContentController)
            linkHover.onLinkHover?(nil)
            linkHover.onLinkHover = nil
            coordinator.linkHover = nil
        }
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

        /// Called after every size change, with whether the width changed.
        var onSizeChange: (@MainActor (_ widthChanged: Bool) -> Void)?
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

        /// Let the menu be adapted before it shows (called by AppKit).
        ///
        /// - Parameters:
        ///   - menu: WebKit's context menu.
        ///   - event: The click that opens it.
        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
            super.willOpenMenu(menu, with: event)
            onWillOpenMenu?(menu)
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
    @MainActor
    final class Coordinator {
        /// The view height while measuring.
        static let collapsedHeight: CGFloat = 1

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
            didSet { quoteToggle?.onToggle = { [weak self] change in self?.quoteToggled(change: change) } }
        }
        /// The height last reported for the current document, once measured.
        private var measuredHeight: CGFloat?
        /// Lifts the dark pictures of a darkened document.
        var imageLifter: ImageLifter = .shared
        /// The message id and document last loaded, and the pane colour it
        /// is darkened onto (`nil` for a document shown as it is).
        private var loaded: (messageID: UInt64?, document: String, darkenedPane: ThemeColor?)?
        /// Counts loads, so work started for an earlier load can tell it is stale.
        private var generation: Int = 0
        /// Whether the current document finished loading (and, when it is
        /// darkened, the script has run).
        private var finished: Bool = false
        /// Whether a measurement is due.
        private var needsMeasure: Bool = false
        /// The debounced re-measure after width changes.
        private var widthTask: Task<Void, Never>?
        /// The web view.
        private weak var webView: FittingWebView?

        /// Create a coordinator.
        ///
        /// - Parameters:
        ///   - schemeHandler: The inline image handler.
        ///   - navigationGuard: The navigation delegate.
        ///   - imageMenu: The context menu controller and UI delegate.
        init(schemeHandler: CIDSchemeHandler, navigationGuard: NavigationGuard, imageMenu: ImageMenuController) {
            self.schemeHandler = schemeHandler
            self.navigationGuard = navigationGuard
            self.imageMenu = imageMenu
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
                if widthChanged {
                    self?.widthChanged()
                } else {
                    self?.measureIfReady()
                }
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
            if let loaded, loaded.messageID == messageID, loaded.document == document, loaded.darkenedPane == darkenedPane {
                return
            }
            loaded = (messageID, document, darkenedPane)
            generation += 1
            finished = false
            measuredHeight = nil
            schemeHandler.messageID = messageID
            navigationGuard.expectInitialLoad()
            // The new document starts unscaled; its own fit comes with its measurement.
            Self.apply(.natural, to: webView)
            requestMeasurement()
            webView.loadHTMLString(document, baseURL: nil)
        }

        /// Take a finished load: darken the document first when it is to be
        /// darkened, then let it be measured; its dark pictures are lifted
        /// after that, in the background. A load that was replaced meanwhile
        /// is dropped.
        private func didFinishLoading() {
            guard let pane = loaded?.darkenedPane, let webView else {
                finished = true
                measureIfReady()
                return
            }
            let generation: Int = self.generation
            Task { @MainActor [weak self, weak webView] in
                guard let webView else {
                    return
                }
                let summary: DarkenScript.Summary? = await DarkenScript.run(in: webView, pane: pane)
                guard let self, self.generation == generation else {
                    return
                }
                self.finished = true
                self.measureIfReady()
                if let candidates = summary?.candidates, !candidates.isEmpty {
                    self.lift(candidates, generation: generation)
                }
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
            let schemeHandler: CIDSchemeHandler = self.schemeHandler
            Task { @MainActor [weak self, weak webView] in
                for candidate in candidates.prefix(ImageLifter.maxCandidates) {
                    let dataURL: String? = await lifter.dataURL(for: candidate.source, allowsRemote: allowsRemote) { url in
                        await schemeHandler.image(for: url)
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
                onContentHeight(Coordinator.collapsedHeight)
                self?.measureIfReady()
            }
        }

        /// Measure when the document finished loading and the view is collapsed.
        private func measureIfReady() {
            guard needsMeasure, finished, let webView, let onContentHeight,
                webView.frame.height <= Coordinator.collapsedHeight + 0.5
            else {
                return
            }
            needsMeasure = false
            let document: String? = loaded?.document
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else {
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
                onContentHeight(height ?? 480)
            }
        }

        /// Take a folded quote's opening or closing: give a fitted view its
        /// new height from the change the script reported, or measure it
        /// again when the change is not known or no measurement stands.
        ///
        /// - Parameter change: How much taller the document became, in CSS
        ///   pixels; `nil` when the script could not tell.
        private func quoteToggled(change: Double?) {
            guard let onContentHeight, let webView else {
                return
            }
            guard finished, !needsMeasure, let change, let measuredHeight,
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
