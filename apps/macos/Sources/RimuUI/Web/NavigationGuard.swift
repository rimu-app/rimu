import AppKit
import WebKit

/// The message web view's navigation delegate; applies `NavigationPolicy`.
@MainActor
public final class NavigationGuard: NSObject, WKNavigationDelegate {
    /// Loads of the app's own document announced and not yet decided. A
    /// count, not a flag: two documents loaded back to back (the compose
    /// preview's empty first document, then the rendered one) must both be
    /// allowed; with a flag the second was cancelled and the preview stayed
    /// blank until the next edit.
    private var pendingInitialLoads: Int = 0

    /// Whether an announced load of the app's own document is still to come.
    public var awaitingInitialLoad: Bool {
        pendingInitialLoads > 0
    }

    /// Opens URLs outside the app; injected for tests.
    private let openExternally: @MainActor (URL) -> Void
    /// Removes tracking parameters from a link before it opens; injected for tests.
    private let cleanLink: @MainActor (URL) -> URL

    /// Create a guard.
    ///
    /// - Parameters:
    ///   - openExternally: Opens a URL outside the message; defaults to
    ///     `ExternalLinks.open` (the default browser, and Rimu's own compose
    ///     window for a `mailto:` link).
    ///   - cleanLink: Removes tracking parameters from a clicked link;
    ///     defaults to the core's `LinkCleaner.clean`.
    public init(
        openExternally: @escaping @MainActor (URL) -> Void = { ExternalLinks.open($0) },
        cleanLink: @escaping @MainActor (URL) -> URL = { LinkCleaner.clean($0) }
    ) {
        self.cleanLink = cleanLink
        self.openExternally = openExternally
    }

    /// Open a clicked link outside the app, without its tracking parameters.
    ///
    /// - Parameter url: The link `NavigationPolicy` chose to open externally.
    func openClickedLink(_ url: URL) {
        openExternally(cleanLink(url))
    }

    /// Called when a document (with its images) finished loading.
    public var onFinish: (@MainActor (WKWebView) -> Void)?
    /// The navigation whose finish was reported last, so that a listener
    /// can tell its own load's finish from a late one of an earlier load.
    public private(set) weak var lastFinishedNavigation: WKNavigation?
    /// Called when the web view's content process ended (a crash, or the
    /// system took it); the view shows nothing from then on.
    public var onProcessTerminated: (@MainActor () -> Void)?

    /// Called when a main-frame navigation that no link click started was
    /// cancelled: a load of the app's own document that was not announced,
    /// or whose announcement an earlier, stopped load used up.
    public var onCancelledLoad: (@MainActor () -> Void)?

    /// Report a finished load (called by WebKit).
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - navigation: The navigation.
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        lastFinishedNavigation = navigation
        onFinish?(webView)
    }

    /// Report that the content process ended (called by WebKit).
    ///
    /// - Parameter webView: The web view.
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onProcessTerminated?()
    }

    /// Announce that the next main-frame load of `about:blank` is the app's own document.
    public func expectInitialLoad() {
        pendingInitialLoads += 1
    }

    /// Forget announced loads that never came to a decision (a load that
    /// was stopped first), so that they cannot let a later navigation
    /// through. Called before a web view is handed to another message.
    public func forgetAnnouncedLoads() {
        pendingInitialLoads = 0
    }

    /// Decide a navigation with `NavigationPolicy`; an allowed one uses up
    /// one announced load.
    ///
    /// - Parameters:
    ///   - url: The URL.
    ///   - isLinkActivation: Whether the user clicked a link.
    ///   - isMainFrame: Whether it targets the main frame.
    /// - Returns: The decision.
    func decide(url: URL?, isLinkActivation: Bool, isMainFrame: Bool) -> NavigationDecision {
        let decision: NavigationDecision = NavigationPolicy.decide(
            url: url, isLinkActivation: isLinkActivation, isMainFrame: isMainFrame, awaitingInitialLoad: awaitingInitialLoad)
        switch decision {
        case .allow:
            pendingInitialLoads = max(0, pendingInitialLoads - 1)
        case .cancel, .openExternally:
            break
        }
        return decision
    }

    /// Decide a navigation (called by WebKit).
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - navigationAction: The navigation.
    ///   - decisionHandler: Receives allow or cancel.
    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let decision: NavigationDecision = decide(
            url: navigationAction.request.url,
            isLinkActivation: navigationAction.navigationType == .linkActivated,
            isMainFrame: navigationAction.targetFrame?.isMainFrame ?? false
        )
        switch decision {
        case .allow:
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
            if navigationAction.navigationType != .linkActivated, navigationAction.targetFrame?.isMainFrame ?? false {
                onCancelledLoad?()
            }
        case .openExternally(let url):
            decisionHandler(.cancel)
            openClickedLink(url)
        }
    }
}
