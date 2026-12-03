import KitteCore
import SwiftUI

/// A place where the app draws text that a search can match.
public enum HighlightPlace: CaseIterable, Equatable, Sendable {
    /// A subject line.
    case subject
    /// A sender's name or address.
    case sender
    /// A body preview.
    case body
    /// An attachment's file name.
    case attachmentName
}

extension SearchHighlight {
    /// The words highlighted in a place.
    ///
    /// - Parameter place: The place.
    /// - Returns: The core's list for it.
    public func terms(for place: HighlightPlace) -> [String] {
        switch place {
        case .subject:
            return subject
        case .sender:
            return sender
        case .body:
            return body
        case .attachmentName:
            return attachmentNames
        }
    }
}

/// Text the app draws with the words a search matched picked out (Figma
/// "02 · Search results": the matched word in text/accent, Semibold, the same
/// size, no background).
public enum MatchText {
    /// Cut a text into matched and unmatched pieces.
    ///
    /// - Parameters:
    ///   - text: The text as shown.
    ///   - highlight: The search's words; `nil` outside a search.
    ///   - place: Where the text is shown.
    /// - Returns: The pieces in order; one unmatched piece when nothing matches.
    public static func parts(_ text: String, highlight: SearchHighlight?, place: HighlightPlace) -> [SnippetPart] {
        let terms: [String] = highlight?.terms(for: place) ?? []
        guard !terms.isEmpty, !text.isEmpty else {
            return [SnippetPart(text: text, highlighted: false)]
        }
        let parts: [SnippetPart] = highlightText(text: text, terms: terms)
        return parts.isEmpty ? [SnippetPart(text: text, highlighted: false)] : parts
    }

    /// Style pieces for display.
    ///
    /// - Parameters:
    ///   - parts: The pieces.
    ///   - font: The font of the surrounding text; matched pieces use its Semibold.
    /// - Returns: One attributed string; unmatched pieces carry no attributes,
    ///   so they take the view's own font and colour.
    public static func attributed(_ parts: [SnippetPart], font: Font) -> AttributedString {
        var result: AttributedString = AttributedString()
        for part in parts {
            var piece: AttributedString = AttributedString(part.text)
            if part.highlighted {
                // Explicit attribute keys: the key-path shorthand is not Sendable-clean.
                piece[AttributeScopes.SwiftUIAttributes.FontAttribute.self] = font.weight(.semibold)
                piece[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Palette.textAccent
            }
            result.append(piece)
        }
        return result
    }
}

/// The words of the search being browsed, for the views under it; `nil`
/// outside a search and for a result found by meaning alone.
private struct SearchHighlightKey: EnvironmentKey {
    /// No search.
    static let defaultValue: SearchHighlight? = nil
}

extension EnvironmentValues {
    /// The words of the search being browsed (see `MatchedText`).
    public var searchHighlight: SearchHighlight? {
        get { self[SearchHighlightKey.self] }
        set { self[SearchHighlightKey.self] = newValue }
    }
}
