import KitteCore
import SwiftUI

/// A search excerpt with the matched words highlighted.
struct SnippetText: View {
    /// The excerpt pieces from the core.
    let parts: [SnippetPart]

    /// The excerpt as one text run, matched pieces in text/accent Semibold.
    var body: some View {
        Text(MatchText.attributed(parts, font: Typography.callout))
            .font(Typography.callout)
            .foregroundStyle(Palette.textSecondary)
    }
}
