import Foundation
import ShideCore

/// What the link destination label (Figma 201:24158) says for a link in a
/// message: the address without its scheme, cleaned the way a click will
/// clean it, and whether tracking parameters were removed.
public struct LinkDestination: Equatable, Sendable {
    /// The address without "https://" or "http://", untruncated.
    public let text: String
    /// Whether the core's `cleanLink` removed tracking parameters, so the
    /// label adds "tracking removed".
    public let trackingRemoved: Bool

    /// The schemes the label is shown for: links that open as web pages.
    static let schemes: Set<String> = ["http", "https"]

    /// The destination of a link in a message.
    ///
    /// - Parameters:
    ///   - href: The link's absolute address, as the web view reported it.
    ///   - clean: Removes tracking parameters (the core's `cleanLink`).
    /// - Returns: The destination, or `nil` for anything but an `http` or
    ///   `https` address (no label then).
    public static func make(href: String, clean: (String) -> CleanedLink) -> LinkDestination? {
        guard let url = URL(string: href), let scheme = url.scheme?.lowercased(), schemes.contains(scheme),
            url.host != nil
        else {
            return nil
        }
        let cleaned: CleanedLink = clean(href)
        let removed: Bool = !cleaned.removed.isEmpty && URL(string: cleaned.url) != nil
        let shown: String = removed ? cleaned.url : href
        return LinkDestination(text: withoutScheme(shown), trackingRemoved: removed)
    }

    /// An address without its leading "scheme://".
    ///
    /// - Parameter address: An absolute `http` or `https` address.
    /// - Returns: The rest of the address.
    static func withoutScheme(_ address: String) -> String {
        guard let range = address.range(of: "://") else {
            return address
        }
        return String(address[range.upperBound...])
    }
}

/// Middle truncation for the link destination label: the host and the end
/// of the path stay, whole path segments in between give way to "…"
/// ("northside.example/shop/collections/…/winter-roast-250g").
public enum LinkDestinationText {
    /// The ellipsis that stands for what was cut.
    static let ellipsis: String = "…"

    /// Shorten an address (without scheme) until it fits.
    ///
    /// Keeps the host and the last path segment, then as many leading
    /// segments as fit, then more trailing ones, with "…" for the segments
    /// left out. When even "host/…/last" does not fit, keeps the host and as
    /// much of the end as fits ("host/…ast-250g"); when the host alone does
    /// not fit, keeps the start and the end of the text around "…".
    ///
    /// - Parameters:
    ///   - text: The address without its scheme.
    ///   - fits: Whether a candidate fits the label's width.
    /// - Returns: `text` when it fits, else the shortened text.
    public static func truncate(_ text: String, fits: (String) -> Bool) -> String {
        if fits(text) {
            return text
        }
        guard let slash = text.firstIndex(of: "/") else {
            return middle(text, fits: fits)
        }
        let host: String = String(text[..<slash])
        let segments: [String] = text[text.index(after: slash)...].split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        if segments.count >= 2 {
            let candidate: (Int, Int) -> String = { head, tail in
                ([host] + segments.prefix(head) + [ellipsis] + segments.suffix(tail)).joined(separator: "/")
            }
            if fits(candidate(0, 1)) {
                var head: Int = 0
                var tail: Int = 1
                while head + tail < segments.count - 1 && fits(candidate(head + 1, tail)) {
                    head += 1
                }
                while head + tail < segments.count - 1 && fits(candidate(head, tail + 1)) {
                    tail += 1
                }
                return candidate(head, tail)
            }
        }
        let prefix: String = host + "/" + ellipsis
        guard fits(prefix) else {
            return middle(text, fits: fits)
        }
        let rest: [Character] = Array(text[text.index(after: slash)...])
        var kept: Int = 0
        while kept < rest.count && fits(prefix + String(rest.suffix(kept + 1))) {
            kept += 1
        }
        return prefix + String(rest.suffix(kept))
    }

    /// Keep the start and the end of a text around "…", as much as fits.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - fits: Whether a candidate fits.
    /// - Returns: The shortened text ("…" alone when nothing else fits).
    static func middle(_ text: String, fits: (String) -> Bool) -> String {
        let characters: [Character] = Array(text)
        let candidate: (Int) -> String = { kept in
            String(characters.prefix((kept + 1) / 2)) + ellipsis + String(characters.suffix(kept / 2))
        }
        var kept: Int = 0
        while kept < characters.count && fits(candidate(kept + 1)) {
            kept += 1
        }
        return candidate(kept)
    }
}
