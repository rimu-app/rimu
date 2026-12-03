import Foundation

/// Inline images in Markdown drafts: `![name](cid:<id>)` references, their
/// content ids, and rewriting them for the live preview.
public enum InlineImages {
    /// Matches an image reference to a content id: `![alt](cid:id)`.
    static let referencePattern: String = #"!\[([^\]\n]*)\]\(cid:([^)\s]+)\)"#

    /// A new content id, unique per image: `img-<uuid>@kitte`.
    ///
    /// - Returns: The content id.
    public static func newContentID() -> String {
        "img-\(UUID().uuidString.lowercased())@kitte"
    }

    /// The Markdown that shows an image: `![name](cid:<id>)`, with brackets
    /// and newlines removed from the name so the reference stays one token.
    ///
    /// - Parameters:
    ///   - name: The image's name (alt text).
    ///   - cid: Its content id.
    /// - Returns: The Markdown.
    public static func reference(name: String, cid: String) -> String {
        let alt: String = name.filter { $0 != "[" && $0 != "]" && !$0.isNewline }
        return "![\(alt)](cid:\(cid))"
    }

    /// The content ids the Markdown references, in order.
    ///
    /// - Parameter markdown: The draft body.
    /// - Returns: The ids.
    public static func references(in markdown: String) -> [String] {
        matches(in: markdown).map(\.cid)
    }

    /// The Markdown with every reference to a content id removed.
    ///
    /// - Parameters:
    ///   - cid: The content id.
    ///   - markdown: The draft body.
    /// - Returns: The body without those references.
    public static func removingReferences(to cid: String, in markdown: String) -> String {
        var result: String = markdown
        for match in matches(in: markdown).reversed() where match.cid == cid {
            result.replaceSubrange(match.range, with: "")
        }
        return result
    }

    /// The ranges of every reference, for styling them as tokens in the editor.
    ///
    /// - Parameter markdown: The text.
    /// - Returns: The ranges as `NSRange`s.
    public static func referenceRanges(in markdown: String) -> [NSRange] {
        matches(in: markdown).map { NSRange($0.range, in: markdown) }
    }

    /// The preview document with `cid:` image sources pointed at `kitte-cid:`,
    /// which the preview's scheme handler serves from the draft (the core's
    /// preview leaves `cid:` alone and its policy only allows `kitte-cid:`).
    ///
    /// - Parameter document: The preview document.
    /// - Returns: The rewritten document.
    public static func previewDocument(_ document: String) -> String {
        document.replacingOccurrences(of: #"src="cid:"#, with: #"src="kitte-cid:"#)
    }

    /// One reference in a text.
    struct Match {
        /// Its range.
        let range: Range<String.Index>
        /// The content id.
        let cid: String
    }

    /// Find every reference.
    ///
    /// - Parameter markdown: The text.
    /// - Returns: The matches in order.
    static func matches(in markdown: String) -> [Match] {
        guard let regex = try? NSRegularExpression(pattern: referencePattern) else {
            return []
        }
        let whole: NSRange = NSRange(markdown.startIndex..., in: markdown)
        return regex.matches(in: markdown, range: whole).compactMap { result in
            guard let range = Range(result.range, in: markdown), let cidRange = Range(result.range(at: 2), in: markdown)
            else {
                return nil
            }
            return Match(range: range, cid: String(markdown[cidRange]))
        }
    }
}
