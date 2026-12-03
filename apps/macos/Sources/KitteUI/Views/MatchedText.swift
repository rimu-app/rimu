import KitteCore
import SwiftUI

/// A line of app-drawn text with the words the browsed search matched in
/// text/accent Semibold (see `MatchText`). The words come from the
/// environment (`searchHighlight`), so outside a search it is plain text.
/// The caller sets the colour and the line limit; the font is passed in
/// because the matched words need its Semibold.
struct MatchedText: View {
    /// The text as shown.
    let text: String
    /// Where it is shown; `nil` for a placeholder ("(no subject)", "You"),
    /// which is never matched.
    let place: HighlightPlace?
    /// The text's font.
    let font: Font
    /// The browsed search's words.
    @Environment(\.searchHighlight) private var highlight: SearchHighlight?

    /// The text, matched words picked out.
    var body: some View {
        if let place, highlight != nil {
            Text(MatchText.attributed(MatchText.parts(text, highlight: highlight, place: place), font: font))
                .font(font)
        } else {
            Text(text)
                .font(font)
        }
    }
}
