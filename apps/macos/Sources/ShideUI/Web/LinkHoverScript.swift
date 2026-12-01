import WebKit

/// Reports the link under the pointer or keyboard focus in a message web
/// view to the app, for the link destination label.
///
/// WebKit has no public hover callback, so the app adds its own user script.
/// The message's JavaScript stays off (`allowsContentJavaScript` is false;
/// user scripts are not page content) and the document's
/// Content-Security-Policy is untouched. The script runs in an isolated
/// content world of its own, in the main frame only: the page cannot see its
/// variables or call its message handler, which is registered in that world
/// alone. It only listens for `mouseover`, `mouseout`, `focusin` and
/// `focusout` and posts one thing: the absolute address of the link now
/// under the pointer or focus, or an empty string when there is none. It
/// changes nothing in the page. The app accepts only a string of bounded
/// length from that world and the main frame, and shows a label only for
/// `http`/`https` addresses (`LinkDestination`).
@MainActor
public enum LinkHoverScript {
    /// The isolated content world the script runs in.
    public static let world: WKContentWorld = WKContentWorld.world(name: "app.shide.linkHover")
    /// The name of the script's only message handler.
    public static let handlerName: String = "shideLinkHover"
    /// The longest address accepted; longer reports are ignored.
    public static let maxLength: Int = 8192

    /// The script's source.
    static let source: String = """
        (() => {
          "use strict";
          const handlers = window.webkit && window.webkit.messageHandlers;
          const handler = handlers && handlers.\(handlerName);
          if (!handler) { return; }
          let current = "";
          const linkOf = (target) => {
            let node = target;
            while (node && node.nodeType !== 1) { node = node.parentNode; }
            const link = node && typeof node.closest === "function" ? node.closest("a[href], area[href]") : null;
            return link && typeof link.href === "string" ? link.href : "";
          };
          const report = (href) => {
            if (href !== current) { current = href; handler.postMessage(href); }
          };
          document.addEventListener("mouseover", (event) => report(linkOf(event.target)), true);
          document.addEventListener("mouseout", (event) => { if (!event.relatedTarget) { report(""); } }, true);
          document.addEventListener("focusin", (event) => report(linkOf(event.target)), true);
          document.addEventListener("focusout", (event) => { if (!event.relatedTarget) { report(""); } }, true);
        })();
        """

    /// Add the script and its handler to a configuration's content controller.
    ///
    /// - Parameters:
    ///   - configuration: The message web view's configuration, before the web view is made.
    ///   - handler: Receives the reports.
    public static func install(into configuration: WKWebViewConfiguration, handler: LinkHoverMessageHandler) {
        let controller: WKUserContentController = configuration.userContentController
        controller.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        controller.add(handler, contentWorld: world, name: handlerName)
    }

    /// Remove the handler (the web view is going away).
    ///
    /// - Parameter controller: The web view's content controller.
    public static func uninstall(from controller: WKUserContentController) {
        controller.removeScriptMessageHandler(forName: handlerName, contentWorld: world)
        controller.removeAllUserScripts()
    }

    /// The address a report carries.
    ///
    /// - Parameter body: The message body the script posted.
    /// - Returns: The address, or `nil` for "no link", a non-string body or
    ///   one longer than `maxLength`.
    public static func href(from body: Any) -> String? {
        guard let text = body as? String, !text.isEmpty, text.utf16.count <= maxLength else {
            return nil
        }
        return text
    }
}

/// The message handler of `LinkHoverScript`: passes on reports from the
/// script's own world and the main frame, and ignores everything else.
@MainActor
public final class LinkHoverMessageHandler: NSObject, WKScriptMessageHandler {
    /// Receives the address under the pointer or focus, or `nil` for none.
    public var onLinkHover: (@MainActor (String?) -> Void)?

    /// Create a handler.
    ///
    /// - Parameter onLinkHover: Receives the reports.
    public init(onLinkHover: (@MainActor (String?) -> Void)? = nil) {
        self.onLinkHover = onLinkHover
    }

    /// Take a report (called by WebKit).
    ///
    /// - Parameters:
    ///   - userContentController: The content controller.
    ///   - message: The script's message.
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.world == LinkHoverScript.world, message.frameInfo.isMainFrame else {
            return
        }
        onLinkHover?(LinkHoverScript.href(from: message.body))
    }
}
