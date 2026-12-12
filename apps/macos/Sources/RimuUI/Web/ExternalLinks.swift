import AppKit

/// Where a link clicked in a message goes: a `mailto:` link to Rimu's own
/// compose window, whether or not Rimu is the Mac's mail app; everything
/// else (`http`, `https`) to the system, which opens the default browser.
@MainActor
public enum ExternalLinks {
    /// What to do with a clicked link.
    public enum Target: Equatable {
        /// Compose a message in Rimu.
        case compose(MailtoLink)
        /// Hand the URL to the system.
        case system(URL)
    }

    /// Decide where a link goes.
    ///
    /// - Parameter url: The link `NavigationPolicy` let out of the message.
    /// - Returns: `.compose` for a readable `mailto:` link, `.system` otherwise.
    public static func target(of url: URL) -> Target {
        if url.scheme?.lowercased() == "mailto", let link = MailtoLink.parse(url) {
            return .compose(link)
        }
        return .system(url)
    }

    /// Open a clicked link.
    ///
    /// - Parameter url: The link.
    public static func open(_ url: URL) {
        switch target(of: url) {
        case .compose(let link):
            RimuAppDelegate.open(link)
        case .system(let url):
            NSWorkspace.shared.open(url)
        }
    }
}
