import Foundation

/// Inline images of a draft's quoted original (`QuotedOriginal.html`, the
/// forwarded message kept as HTML): the core references each as a
/// double-quoted attribute value `"cid:<percent-encoded content id>"`
/// (every byte outside `A-Za-z0-9-._~` encoded, so `a@b.c` is `cid:a%40b.c`).
/// An attachment referenced there is shown inside the original, exactly as
/// one referenced from the Markdown is shown in the text.
public enum QuotedInlineImages {
    /// Matches one whole quoted attribute value that is a `cid:` reference.
    static let referencePattern: String = #""cid:([^"]*)""#

    /// The content ids the quoted HTML references, decoded.
    ///
    /// Whole attribute values are matched and percent-decoded, so the id `a`
    /// is not found in `"cid:ab"` and the hex digits' case does not matter.
    ///
    /// - Parameter html: The quoted original's HTML fragment.
    /// - Returns: The referenced content ids.
    public static func contentIDs(in html: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: referencePattern) else {
            return []
        }
        let whole: NSRange = NSRange(html.startIndex..., in: html)
        let ids: [String] = regex.matches(in: html, range: whole).compactMap { result in
            guard let range = Range(result.range(at: 1), in: html) else {
                return nil
            }
            let encoded: String = String(html[range])
            return encoded.removingPercentEncoding ?? encoded
        }
        return Set(ids)
    }

    /// Whether the quoted HTML references a content id.
    ///
    /// - Parameters:
    ///   - cid: The attachment's content id, as stored (not encoded).
    ///   - html: The quoted original's HTML fragment.
    /// - Returns: `true` when an attribute value of the HTML is exactly this id's `cid:` reference.
    public static func references(_ cid: String, in html: String) -> Bool {
        contentIDs(in: html).contains(cid)
    }
}
