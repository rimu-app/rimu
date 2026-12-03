import WebKit

/// Builds the locked-down configuration for the message web view.
@MainActor
public enum MessageWebViewConfiguration {
    /// Make a configuration: JavaScript off, no persistent data, no automatic
    /// windows or media, and the `kitte-cid` scheme served by `schemeHandler`.
    ///
    /// - Parameter schemeHandler: The handler for inline images.
    /// - Returns: A fresh configuration.
    public static func make(schemeHandler: CIDSchemeHandler) -> WKWebViewConfiguration {
        let configuration: WKWebViewConfiguration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: CIDURL.scheme)
        return configuration
    }
}
