import Foundation

/// A draft's text when its own "Add signature" checkbox is ticked or
/// unticked: the sending account's signature block is written into the text
/// or taken out of it, in place. A signature the user edited by hand no
/// longer matches the block and is left alone, with the rest of the text.
extension ComposeDraft {
    /// A draft's text with the account's signature written into it.
    ///
    /// New mail and a forward get the block after the user's text (a
    /// forward's original travels apart from the text). A reply gets it
    /// under the quote when the account places it at the very end; placed
    /// after the user's text, it goes between the typing space and the
    /// quote, or right above the quote's first line when something was
    /// typed already. A reply whose quote cannot be found gets it last.
    ///
    /// - Parameters:
    ///   - signature: What the account writes and where; an empty text writes nothing.
    ///   - markdown: The draft's text.
    ///   - kind: The kind of mail.
    /// - Returns: The text with the block; unchanged when it holds the block already.
    public static func addingSignature(_ signature: DraftSignature, to markdown: String, kind: DraftKind) -> String {
        let block: String = signatureBlock(signature.text)
        guard !block.isEmpty, blockRange(of: block, in: markdown) == nil else {
            return markdown
        }
        switch kind {
        case .new, .forward:
            return markdown + block
        case .reply:
            switch signature.position {
            case .atEnd:
                return withSignature(block, below: markdown)
            case .afterText:
                if markdown.hasPrefix("\n\n") {
                    return withSignature(block, above: markdown)
                }
                guard let quote = quoteStart(in: markdown) else {
                    return markdown + block
                }
                var above: Substring = markdown[..<quote]
                while let last = above.last, last.isNewline {
                    above = above.dropLast()
                }
                return above + block + "\n\n" + markdown[quote...]
            }
        }
    }

    /// A draft's text without the account's signature.
    ///
    /// The block is taken out where it stands as the editor wrote it: at the
    /// end of the text, or followed by a line break (above a reply's quote,
    /// or with more text typed under it). An untouched reply gets its two
    /// typing lines back.
    ///
    /// - Parameters:
    ///   - signature: What the account wrote; an empty text removes nothing.
    ///   - markdown: The draft's text.
    /// - Returns: The text without the block; unchanged when the block is
    ///   not there as written (the user edited or deleted it).
    public static func removingSignature(_ signature: DraftSignature, from markdown: String) -> String {
        let block: String = signatureBlock(signature.text)
        guard !block.isEmpty, let range = blockRange(of: block, in: markdown) else {
            return markdown
        }
        let before: Substring = markdown[..<range.lowerBound]
        let after: Substring = markdown[range.upperBound...]
        if before.isEmpty, !after.isEmpty {
            // An untouched reply: the typing space comes back above the quote.
            return "\n\n" + after.drop(while: { $0.isNewline })
        }
        return String(before + after)
    }

    /// Where a signature block stands in a text as the editor wrote it: its
    /// last occurrence that ends the text or is followed by a line break (so
    /// a signature that is the start of a longer, edited one does not count).
    ///
    /// - Parameters:
    ///   - block: The block from `signatureBlock(_:)`.
    ///   - markdown: The draft's text.
    /// - Returns: The block's range, or `nil` when it is not there.
    static func blockRange(of block: String, in markdown: String) -> Range<String.Index>? {
        var searchEnd: String.Index = markdown.endIndex
        while let range = markdown.range(of: block, options: .backwards, range: markdown.startIndex..<searchEnd) {
            if range.upperBound == markdown.endIndex || markdown[range.upperBound].isNewline {
                return range
            }
            searchEnd = range.lowerBound
        }
        return nil
    }

    /// Where the quoted original starts in a reply's text: the first line of
    /// the run of quote lines (`>`) that ends the text, or the "… wrote:"
    /// line that introduces it.
    ///
    /// - Parameter markdown: The reply's text.
    /// - Returns: The index of the quote's first line, or `nil` when the
    ///   text does not end with quoted lines.
    static func quoteStart(in markdown: String) -> String.Index? {
        var lines: [Substring] = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        while let last = lines.last, last.allSatisfy(\.isWhitespace) {
            lines.removeLast()
        }
        var first: Int = lines.count
        while first > 0, lines[first - 1].hasPrefix(">") || lines[first - 1].allSatisfy(\.isWhitespace) {
            first -= 1
        }
        // The run starts at its first quote line, not at blank lines above it.
        while first < lines.count, !lines[first].hasPrefix(">") {
            first += 1
        }
        guard first < lines.count else {
            return nil
        }
        var introduction: Int = first
        while introduction > 0, lines[introduction - 1].allSatisfy(\.isWhitespace) {
            introduction -= 1
        }
        if introduction > 0, lines[introduction - 1].hasSuffix("wrote:") {
            first = introduction - 1
        }
        return lines[first].startIndex
    }
}
