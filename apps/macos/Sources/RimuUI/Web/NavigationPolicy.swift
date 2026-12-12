import Foundation

/// What to do with a navigation in the message web view.
public enum NavigationDecision: Equatable, Sendable {
    /// Let the web view load it (only the initial document).
    case allow
    /// Refuse it.
    case cancel
    /// Refuse it and open the URL outside the message: in the default
    /// browser, or for `mailto:` in Rimu's compose window (`ExternalLinks`).
    case openExternally(URL)
}

/// The message web view's navigation rules, kept pure so they can be tested.
///
/// Only the document loaded with `loadHTMLString(_:baseURL: nil)` (which
/// navigates to `about:blank`) may load, and only once per document. Clicked
/// `http`, `https` and `mailto` links leave the message (`ExternalLinks`:
/// the browser, or Rimu's own compose window); everything else
/// (redirects, meta refresh, other schemes, frames) is cancelled.
public enum NavigationPolicy {
    /// Schemes that clicked links may open outside the app.
    public static let externalSchemes: Set<String> = ["http", "https", "mailto"]

    /// Decide a navigation.
    ///
    /// - Parameters:
    ///   - url: The target URL.
    ///   - isLinkActivation: Whether the user clicked a link.
    ///   - isMainFrame: Whether the navigation targets the main frame.
    ///   - awaitingInitialLoad: Whether the app just called `loadHTMLString` and
    ///     this would be that load.
    /// - Returns: The decision.
    public static func decide(
        url: URL?,
        isLinkActivation: Bool,
        isMainFrame: Bool,
        awaitingInitialLoad: Bool
    ) -> NavigationDecision {
        guard let url else {
            return .cancel
        }
        if awaitingInitialLoad && isMainFrame && !isLinkActivation && url.absoluteString == "about:blank" {
            return .allow
        }
        if isLinkActivation, let scheme = url.scheme?.lowercased(), externalSchemes.contains(scheme) {
            return .openExternally(url)
        }
        return .cancel
    }
}
