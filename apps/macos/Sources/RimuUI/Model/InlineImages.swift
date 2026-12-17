import Foundation

/// Inline images in Markdown drafts: `![name](cid:<id>)` references, their
/// content ids, the width written after them (`{width=240}`, see
/// `InlineImageSize`), and rewriting them for the live preview. A written
/// width is part of its reference: it is drawn in the token and leaves
/// with it.
public enum InlineImages {
    /// Matches an image reference to a content id: `![alt](cid:id)`.
    static let referencePattern: String = #"!\[([^\]\n]*)\]\(cid:([^)\s]+)\)"#
    /// The file name a pasted image gets; the image's chip in the text
    /// says "Pasted image" for it.
    public static let pastedFilename: String = "Pasted image.png"
    /// What a written width starts with, right after the reference.
    static let widthPrefix: String = "{width="

    /// A new content id, unique per image: `img-<uuid>@rimu`.
    ///
    /// - Returns: The content id.
    public static func newContentID() -> String {
        "img-\(UUID().uuidString.lowercased())@rimu"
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

    /// The width written after the first reference to a content id.
    ///
    /// - Parameters:
    ///   - cid: The content id.
    ///   - markdown: The draft body.
    /// - Returns: The width, or `nil` when none is written or the
    ///   Markdown does not reference the image.
    public static func width(of cid: String, in markdown: String) -> InlineImageWidth? {
        matches(in: markdown).first { $0.cid == cid }?.width
    }

    /// The Markdown with a width written after every reference to a content
    /// id, in place of the width written there before.
    ///
    /// - Parameters:
    ///   - width: The width, or `nil` to remove a written width.
    ///   - cid: The content id.
    ///   - markdown: The draft body.
    /// - Returns: The body with the width set.
    public static func settingWidth(_ width: InlineImageWidth?, of cid: String, in markdown: String) -> String {
        var result: String = markdown
        for match in matches(in: markdown).reversed() where match.cid == cid {
            result.replaceSubrange(match.widthRange, with: widthSuffix(width))
        }
        return result
    }

    /// A width as it is written after a reference: `{width=240}` or `{width=fit}`.
    ///
    /// - Parameter width: The width, or `nil` for none.
    /// - Returns: The text, empty for no width or pixels outside `InlineImageSize.widthRange`.
    public static func widthSuffix(_ width: InlineImageWidth?) -> String {
        switch width {
        case .pixels(let pixels):
            return InlineImageSize.widthRange.contains(pixels) ? "\(widthPrefix)\(pixels)}" : ""
        case .fit:
            return "\(widthPrefix)\(InlineImageWidth.fitWord)}"
        case nil:
            return ""
        }
    }

    /// The ranges of every reference, for styling them as tokens in the editor.
    ///
    /// - Parameter markdown: The text.
    /// - Returns: The ranges as `NSRange`s.
    public static func referenceRanges(in markdown: String) -> [NSRange] {
        matches(in: markdown).map { NSRange($0.range, in: markdown) }
    }

    /// The preview document with `cid:` image sources pointed at `rimu-cid:`,
    /// which the preview's scheme handler serves from the draft (the core's
    /// preview leaves `cid:` alone and its policy only allows `rimu-cid:`).
    ///
    /// - Parameter document: The preview document.
    /// - Returns: The rewritten document.
    public static func previewDocument(_ document: String) -> String {
        document.replacingOccurrences(of: #"src="cid:"#, with: #"src="rimu-cid:"#)
    }

    /// One reference in a text.
    struct Match {
        /// Its range, a written width included.
        let range: Range<String.Index>
        /// The content id.
        let cid: String
        /// The width written after it, if any.
        let width: InlineImageWidth?
        /// The range of the written width; empty, at the end of the
        /// reference, when there is none.
        let widthRange: Range<String.Index>
    }

    /// Read a width written at the start of a text: `{width=N}` with N a
    /// whole number in `InlineImageSize.widthRange`, or `{width=fit}`.
    ///
    /// - Parameter text: The text right after a reference.
    /// - Returns: The width and the number of characters it takes, or `nil`.
    static func leadingWidth(_ text: Substring) -> (width: InlineImageWidth, length: Int)? {
        guard text.hasPrefix(widthPrefix) else {
            return nil
        }
        let fit: String = InlineImageWidth.fitWord + "}"
        if text.dropFirst(widthPrefix.count).hasPrefix(fit) {
            return (.fit, widthPrefix.count + fit.count)
        }
        let digits: Substring = text.dropFirst(widthPrefix.count).prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 4, text.dropFirst(widthPrefix.count + digits.count).hasPrefix("}"),
            let width = Int(digits), InlineImageSize.widthRange.contains(width)
        else {
            return nil
        }
        return (.pixels(width), widthPrefix.count + digits.count + 1)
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
            var end: String.Index = range.upperBound
            var width: InlineImageWidth?
            if let written = leadingWidth(markdown[end...]) {
                width = written.width
                end = markdown.index(end, offsetBy: written.length)
            }
            return Match(
                range: range.lowerBound..<end, cid: String(markdown[cidRange]), width: width,
                widthRange: range.upperBound..<end)
        }
    }
}
