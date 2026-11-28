import ShideCore
import SwiftUI

/// A search excerpt with the matched words highlighted.
struct SnippetText: View {
    /// The excerpt pieces from the core.
    let parts: [SnippetPart]

    /// The excerpt as one text run, highlighted pieces in semibold on a faint accent wash.
    var body: some View {
        Text(Self.attributed(parts))
            .font(Typography.callout)
            .foregroundStyle(Palette.textSecondary)
    }

    /// Build the attributed excerpt.
    ///
    /// - Parameter parts: The excerpt pieces.
    /// - Returns: One attributed string with the highlighted pieces styled.
    static func attributed(_ parts: [SnippetPart]) -> AttributedString {
        var result: AttributedString = AttributedString()
        for part in parts {
            var piece: AttributedString = AttributedString(part.text)
            if part.highlighted {
                // Explicit attribute keys: the key-path shorthand is not Sendable-clean.
                piece[AttributeScopes.SwiftUIAttributes.FontAttribute.self] = .system(size: 12, weight: .semibold)
                piece[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Palette.textPrimary
                piece[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = Palette.accent.opacity(0.16)
            }
            result.append(piece)
        }
        return result
    }
}
