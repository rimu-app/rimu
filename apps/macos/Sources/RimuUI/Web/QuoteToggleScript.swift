import WebKit

/// Tells the app when a folded quote in a message web view is opened or
/// closed, so the view can be given its new height.
///
/// A folded quote is a `<details data-rimu-level>` element from the core;
/// its three-dot `<summary>` opens and closes it without any script. The
/// message's JavaScript stays off (`allowsContentJavaScript` is false; user
/// scripts are not page content) and the Content-Security-Policy is
/// untouched. Like `LinkHoverScript`, this script runs in an isolated
/// content world of its own, in the main frame only, and its handler is
/// registered in that world alone. It notes the document's height when a
/// quote's button is pressed and, once the quote has opened or closed,
/// posts how much taller the document became, in CSS pixels (negative when it
/// became shorter), and which quotes are open now. It changes one thing in the page: the
/// button's tooltip, "Show Quoted Text" or "Hide Quoted Text".
@MainActor
public enum QuoteToggleScript {
    /// The isolated content world the script runs in.
    public static let world: WKContentWorld = WKContentWorld.world(name: "app.rimu.quoteToggle")
    /// The name of the script's only message handler.
    public static let handlerName: String = "rimuQuoteToggle"
    /// The largest change accepted, in CSS pixels; larger reports count as unknown.
    public static let maxChange: Double = 1_000_000

    /// What the script tells about a quote that was opened or closed.
    public struct Report: Equatable, Sendable {
        /// How much taller the document became, in CSS pixels; `nil` when it is not known.
        public let change: Double?
        /// The places of the quotes that are open now among all folded
        /// quotes, in document order from 0; `nil` when they are not known.
        public let openQuotes: [Int]?
    }

    /// The script's source.
    static let source: String = """
        (() => {
          "use strict";
          const handlers = window.webkit && window.webkit.messageHandlers;
          const handler = handlers && handlers.\(handlerName);
          if (!handler) { return; }
          const height = () => document.documentElement.getBoundingClientRect().height;
          const quoteOf = (target) => {
            let node = target;
            while (node && node.nodeType !== 1) { node = node.parentNode; }
            const summary = node && typeof node.closest === "function" ? node.closest("summary") : null;
            const quote = summary ? summary.parentNode : null;
            return quote && quote.matches && quote.matches("details[data-rimu-level]") ? quote : null;
          };
          let before = null;
          document.addEventListener("click", (event) => {
            if (quoteOf(event.target)) { before = height(); }
          }, true);
          document.addEventListener("toggle", (event) => {
            const quote = event.target;
            if (!quote || !quote.matches || !quote.matches("details[data-rimu-level]")) { return; }
            const summary = quote.querySelector(":scope > summary");
            if (summary) { summary.title = quote.open ? "Hide Quoted Text" : "Show Quoted Text"; }
            const change = before === null ? 0 : height() - before;
            before = null;
            const quotes = Array.from(document.querySelectorAll("details[data-rimu-level]"));
            const open = quotes.flatMap((one, place) => one.open ? [place] : []);
            handler.postMessage({ change, open });
          }, true);
        })();
        """

    /// Add the script and its handler to a configuration's content controller.
    ///
    /// - Parameters:
    ///   - configuration: The message web view's configuration, before the web view is made.
    ///   - handler: Receives the reports.
    public static func install(into configuration: WKWebViewConfiguration, handler: QuoteToggleMessageHandler) {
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
    }

    /// Read a report.
    ///
    /// - Parameter body: The message body the script posted.
    /// - Returns: What it says, as far as it can be read.
    public static func report(from body: Any) -> Report {
        let fields: [String: Any] = body as? [String: Any] ?? [:]
        return Report(change: fields["change"].flatMap(change(from:)), openQuotes: fields["open"] as? [Int])
    }

    /// The height change a report carries.
    ///
    /// - Parameter body: The change the script posted.
    /// - Returns: The change in CSS pixels, or `nil` when the script could
    ///   not tell (no number, not finite, zero, or beyond `maxChange`): the
    ///   view then has to be measured again.
    public static func change(from body: Any) -> Double? {
        guard let number = body as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        let change: Double = number.doubleValue
        guard change.isFinite, abs(change) >= 0.5, abs(change) <= maxChange else {
            return nil
        }
        return change
    }

    /// The height a fitted view takes after a quote opened or closed.
    ///
    /// - Parameters:
    ///   - height: The view's height before, in points.
    ///   - change: The document's change in CSS pixels.
    ///   - pageZoom: The page zoom the body is shown at.
    /// - Returns: The new height in points, rounded up, or `nil` when it
    ///   would not be a real height (the view has to be measured again).
    public static func height(after height: CGFloat, change: Double, pageZoom: CGFloat) -> CGFloat? {
        let result: CGFloat = (height + CGFloat(change) * pageZoom).rounded(.up)
        return result.isFinite && result > BodyLayout.collapsedHeight ? result : nil
    }
}

/// The message handler of `QuoteToggleScript`: passes on reports from the
/// script's own world and the main frame, and ignores everything else.
@MainActor
public final class QuoteToggleMessageHandler: NSObject, WKScriptMessageHandler {
    /// Receives what changed when a quote was opened or closed.
    public var onToggle: (@MainActor (QuoteToggleScript.Report) -> Void)?

    /// Create a handler.
    ///
    /// - Parameter onToggle: Receives the reports.
    public init(onToggle: (@MainActor (QuoteToggleScript.Report) -> Void)? = nil) {
        self.onToggle = onToggle
    }

    /// Take a report (called by WebKit).
    ///
    /// - Parameters:
    ///   - userContentController: The content controller.
    ///   - message: The script's message.
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.world == QuoteToggleScript.world, message.frameInfo.isMainFrame else {
            return
        }
        onToggle?(QuoteToggleScript.report(from: message.body))
    }
}
