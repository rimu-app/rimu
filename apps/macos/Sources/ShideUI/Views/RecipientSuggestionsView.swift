import ShideCore
import SwiftUI

/// The quick reply's "Recipient suggestions" popover (Figma 173:22449):
/// 320 wide, radius 10, bg/elevated, a 1 pt border/subtle, the Popover
/// shadow, padding 6; at most six people rows laid out as the search's
/// PEOPLE list (`SearchHintRowView`: 24 pt avatar, name, address), the
/// selected one (the first at first, then the arrows') bg/selected.
struct RecipientSuggestionsView: View {
    /// The suggestions.
    let suggester: RecipientSuggester
    /// Accepts the suggestion at a position.
    let onPick: (Int) -> Void

    /// The popover's width.
    static let width: CGFloat = 320

    /// The rows.
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(suggester.suggestions.prefix(Int(RecipientSuggester.limit)).enumerated()), id: \.offset) { index, person in
                SearchHintRowView(
                    row: Self.row(for: person), isSelected: index == suggester.highlighted
                ) {
                    onPick(index)
                }
            }
        }
        .padding(6)
        .frame(width: Self.width)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recipient suggestions")
    }

    /// A people row for a suggested person.
    ///
    /// - Parameter person: The person.
    /// - Returns: The row (its name, else the address, then the address).
    static func row(for person: Person) -> SearchHintRow {
        SearchHintRow(
            id: person.email, chips: [], detail: nil,
            person: SearchHintRow.PersonLine(name: PeopleLine.name(of: person), email: person.email),
            choice: .value(person.email))
    }
}
