import AppKit
import WebKit

/// What the reader asked to do with an image in a message.
public enum ImageMenuIntent: Equatable, Sendable {
    /// "Open Image in New Window": open it with its default app.
    case open
    /// "Download Image": save it to the Downloads folder.
    case download
}

/// Makes the web view's own context menu work in a message.
///
/// WebKit's menu offers "Open Image in New Window" and "Download Image" on
/// an image, and "Open Link in New Window" and "Download Linked File" on a
/// link. All four ask the app for a new window or a download, which a message
/// view never gives, so they did nothing. This controller keeps the two
/// image items and carries them out itself, and removes the two link items
/// ("Open Link" already opens the link in the browser) along with the
/// page-navigation items, which have no meaning in a message.
///
/// WebKit has no public way to ask which image is under the pointer, but its
/// "Open Image in New Window" action hands the image's address to the UI
/// delegate (`webView(_:createWebViewWith:for:windowFeatures:)`). So both
/// image items are pointed at this controller, which notes what was asked and
/// then sends WebKit's own open-image action; when the address arrives, it
/// goes to `onImage` with the noted intent and no window is made.
///
/// WebKit offers the two image items for an image that did not load as well
/// (remote content the message's policy blocks, an inline image the message
/// does not have, a download that failed), drawn as a placeholder. There is
/// nothing to open or save then, and asking would fetch a remote image the
/// reader has not allowed, so both items are removed. WebKit adds "Copy
/// Image" only for an image it has, which is how the two cases are told
/// apart.
@MainActor
public final class ImageMenuController: NSObject, WKUIDelegate {
    /// WebKit's identifiers of the context menu items this controller knows.
    enum Item {
        /// "Open Image in New Window".
        static let openImage: String = "WKMenuItemIdentifierOpenImageInNewWindow"
        /// "Download Image".
        static let downloadImage: String = "WKMenuItemIdentifierDownloadImage"
        /// "Copy Image", which WebKit offers only for an image that loaded.
        static let copyImage: String = "WKMenuItemIdentifierCopyImage"
        /// Items that cannot work in a message and are removed.
        static let removed: Set<String> = [
            "WKMenuItemIdentifierOpenLinkInNewWindow",
            "WKMenuItemIdentifierDownloadLinkedFile",
            "WKMenuItemIdentifierOpenFrameInNewWindow",
            "WKMenuItemIdentifierOpenMediaInNewWindow",
            "WKMenuItemIdentifierDownloadMedia",
            "WKMenuItemIdentifierReload",
            "WKMenuItemIdentifierGoBack",
            "WKMenuItemIdentifierGoForward",
        ]
    }

    /// How long a noted intent waits for WebKit to hand over the address.
    static let intentLifetime: TimeInterval = 5

    /// Receives the intent and the image's address (`rimu-cid:`, `data:`,
    /// `http:` or `https:`).
    public var onImage: (@MainActor (ImageMenuIntent, URL) -> Void)?

    /// WebKit's open-image item of the menu last adapted, with the target
    /// and action it had.
    private var opener: (item: NSMenuItem, target: AnyObject?, action: Selector)?
    /// What was asked and when, until the address arrives.
    private var pending: (intent: ImageMenuIntent, at: Date)?
    /// Sends an action to its target; injected for tests.
    private let send: @MainActor (Selector, AnyObject?, NSMenuItem) -> Void
    /// The clock; injected for tests.
    private let now: @MainActor () -> Date

    /// Create a controller.
    ///
    /// - Parameters:
    ///   - send: Sends an action to its target with the given sender;
    ///     defaults to `NSApp.sendAction`.
    ///   - now: The current time; defaults to `Date()`.
    public init(
        send: @escaping @MainActor (Selector, AnyObject?, NSMenuItem) -> Void = { action, target, sender in
            NSApp.sendAction(action, to: target, from: sender)
        },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.send = send
        self.now = now
    }

    /// Forget the menu last adapted and anything asked from it, before the
    /// web view is handed to another message.
    public func reset() {
        opener = nil
        pending = nil
    }

    /// Adapt a context menu WebKit is about to show: remove the items that
    /// cannot work and point the two image items at this controller. Without
    /// WebKit's open-image item there is no way to learn the image's address,
    /// so "Download Image" is removed too. Without "Copy Image" the image
    /// did not load, so both image items are removed.
    ///
    /// - Parameter menu: The menu, changed in place.
    public func adapt(_ menu: NSMenu) {
        opener = nil
        for item in menu.items where Item.removed.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
        let item: (String) -> NSMenuItem? = { identifier in
            menu.items.first { $0.identifier?.rawValue == identifier }
        }
        if item(Item.copyImage) == nil {
            for identifier in [Item.openImage, Item.downloadImage] {
                if let dead = item(identifier) {
                    menu.removeItem(dead)
                }
            }
        }
        if let open = item(Item.openImage), let action = open.action {
            opener = (open, open.target, action)
            open.target = self
            open.action = #selector(openImage(_:))
        }
        if let download = item(Item.downloadImage) {
            if opener == nil {
                menu.removeItem(download)
            } else {
                download.target = self
                download.action = #selector(downloadImage(_:))
            }
        }
        Self.trimSeparators(menu)
    }

    /// Remove separators left at the start or end of a menu, or doubled, after items were removed.
    ///
    /// - Parameter menu: The menu, changed in place.
    static func trimSeparators(_ menu: NSMenu) {
        var previousWasSeparator: Bool = true
        for item in menu.items {
            if item.isSeparatorItem, previousWasSeparator {
                menu.removeItem(item)
            } else {
                previousWasSeparator = item.isSeparatorItem
            }
        }
        if let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(last)
        }
    }

    /// "Open Image in New Window" was chosen.
    ///
    /// - Parameter sender: The menu item.
    @objc func openImage(_ sender: Any?) {
        ask(.open)
    }

    /// "Download Image" was chosen.
    ///
    /// - Parameter sender: The menu item.
    @objc func downloadImage(_ sender: Any?) {
        ask(.download)
    }

    /// Note the intent and have WebKit hand over the image's address.
    ///
    /// - Parameter intent: What was asked.
    private func ask(_ intent: ImageMenuIntent) {
        guard let opener else {
            return
        }
        pending = (intent, now())
        send(opener.action, opener.target, opener.item)
    }

    /// The noted intent, once: `nil` when nothing was asked or it was asked
    /// more than `intentLifetime` ago.
    ///
    /// - Returns: The intent.
    func takeIntent() -> ImageMenuIntent? {
        defer { pending = nil }
        guard let pending, now().timeIntervalSince(pending.at) <= Self.intentLifetime else {
            return nil
        }
        return pending.intent
    }

    /// Take the address WebKit wanted a new window for.
    ///
    /// - Parameter url: The address; `nil` is ignored.
    func receive(_ url: URL?) {
        guard let intent = takeIntent(), let url else {
            return
        }
        onImage?(intent, url)
    }

    /// WebKit asks for a new window (called by WebKit). A message never
    /// opens one; when an image item was just chosen, the address is the
    /// image's and goes to `onImage`.
    ///
    /// - Parameters:
    ///   - webView: The message web view.
    ///   - configuration: The configuration for the new window (unused).
    ///   - navigationAction: Carries the address.
    ///   - windowFeatures: The requested window (unused).
    /// - Returns: Always `nil`: no window is made.
    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        receive(navigationAction.request.url)
        return nil
    }
}
