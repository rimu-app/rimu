import SwiftUI
import WebKit

/// Shows a rendered message document in a locked-down `WKWebView`.
///
/// JavaScript is off, storage is non-persistent, every navigation other than
/// the app's own `loadHTMLString` is cancelled (clicked web and mail links open
/// in the system), and `shide-cid:` images come from the core.
struct MessageWebView: NSViewRepresentable {
    /// The sanitized HTML document from the core.
    let document: String
    /// The message the document belongs to (for inline images); `nil` for a
    /// compose preview, whose `shide-cid:` requests are answered "not found".
    let messageID: UInt64?
    /// Loads inline images off the main thread.
    let loader: CIDSchemeHandler.Loader

    /// Create the coordinator holding the scheme handler and navigation guard.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The coordinator.
    func makeCoordinator() -> Coordinator {
        Coordinator(schemeHandler: CIDSchemeHandler(loader: loader), navigationGuard: NavigationGuard())
    }

    /// Create the web view with the locked-down configuration.
    ///
    /// - Parameter context: Carries the coordinator.
    /// - Returns: The web view.
    func makeNSView(context: Context) -> WKWebView {
        let configuration: WKWebViewConfiguration =
            MessageWebViewConfiguration.make(schemeHandler: context.coordinator.schemeHandler)
        let webView: WKWebView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator.navigationGuard
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        return webView
    }

    /// Load the document when it or the message changed.
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - context: Carries the coordinator.
    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.load(document: document, messageID: messageID, into: webView)
    }

    /// Stop loading and detach the delegate when the view goes away.
    ///
    /// - Parameters:
    ///   - webView: The web view.
    ///   - coordinator: The coordinator.
    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    /// Keeps the handler, the guard and what was last loaded.
    @MainActor
    final class Coordinator {
        /// Serves `shide-cid:` images.
        let schemeHandler: CIDSchemeHandler
        /// Applies the navigation policy.
        let navigationGuard: NavigationGuard
        /// The message id and document last loaded.
        private var loaded: (messageID: UInt64?, document: String)?

        /// Create a coordinator.
        ///
        /// - Parameters:
        ///   - schemeHandler: The inline image handler.
        ///   - navigationGuard: The navigation delegate.
        init(schemeHandler: CIDSchemeHandler, navigationGuard: NavigationGuard) {
            self.schemeHandler = schemeHandler
            self.navigationGuard = navigationGuard
        }

        /// Load a document unless it is already shown.
        ///
        /// - Parameters:
        ///   - document: The HTML document.
        ///   - messageID: Its message.
        ///   - webView: The web view to load into.
        func load(document: String, messageID: UInt64?, into webView: WKWebView) {
            if let loaded, loaded.messageID == messageID, loaded.document == document {
                return
            }
            loaded = (messageID, document)
            schemeHandler.messageID = messageID
            navigationGuard.expectInitialLoad()
            webView.loadHTMLString(document, baseURL: nil)
        }
    }
}
