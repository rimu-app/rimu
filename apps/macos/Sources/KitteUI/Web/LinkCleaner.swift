import Foundation
import KitteCore

/// Strips known tracking parameters (`utm_*`, `fbclid`, `mc_eid`, ...) from
/// a link clicked in a message before it is opened, through the core's
/// `cleanLink`. Only `http`/`https` query parameters on the core's fixed
/// list go; the rest of the link is kept byte for byte and redirects are
/// never unwrapped.
public enum LinkCleaner {
    /// The link to open in place of a clicked one.
    ///
    /// - Parameter url: The clicked link.
    /// - Returns: The link without tracking parameters, or `url` itself when
    ///   nothing was removed (or the result would not parse as a URL).
    public static func clean(_ url: URL) -> URL {
        let cleaned: CleanedLink = cleanLink(url: url.absoluteString)
        guard !cleaned.removed.isEmpty else {
            return url
        }
        return URL(string: cleaned.url) ?? url
    }
}
