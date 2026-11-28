import AppKit
import WebKit

/// The message web view's navigation delegate; applies `NavigationPolicy`.
@MainActor
public final class NavigationGuard: NSObject, WKNavigationDelegate {
    /// True between `expectInitialLoad()` and the load it announces.
    public private(set) var awaitingInitialLoad: Bool = false

    /// Opens URLs outside the app; injected for tests.
    private let openExternally: @MainActor (URL) -> Void

    /// Create a guard.
    ///
    /// - Parameter openExternally: Opens a URL in the default browser or mail
    ///   app; defaults to `NSWorkspace.shared.open`.
    public init(openExternally: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.openExternally = openExternally
    }

    /// Called when a document (with its images) finished loading.
    public var onFinish: (@MainActor (WKWebView) -> Void)?

    /// Report a finished load (called by WebKit).
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - navigation: The navigation.
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish?(webView)
    }

    /// Announce that the next main-frame load of `about:blank` is the app's own document.
    public func expectInitialLoad() {
        awaitingInitialLoad = true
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
        let decision: NavigationDecision = NavigationPolicy.decide(
            url: navigationAction.request.url,
            isLinkActivation: navigationAction.navigationType == .linkActivated,
            isMainFrame: navigationAction.targetFrame?.isMainFrame ?? false,
            awaitingInitialLoad: awaitingInitialLoad
        )
        switch decision {
        case .allow:
            awaitingInitialLoad = false
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
        case .openExternally(let url):
            decisionHandler(.cancel)
            openExternally(url)
        }
    }
}
