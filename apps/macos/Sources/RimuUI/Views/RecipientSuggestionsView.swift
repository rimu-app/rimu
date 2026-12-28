import RimuCore
import SwiftUI

/// The "Recipient suggestions" popover (Figma 173:22449) of the quick reply
/// and the compose window: 320 wide, radius 10, bg/elevated, a 1 pt
/// border/subtle, the Popover shadow, padding 6; at most six people rows laid
/// out as the search's PEOPLE list (`SearchHintRowView`: 24 pt avatar, name,
/// address), the selected one (the first at first, then the arrows')
/// bg/selected. It shows in a child window under its input
/// (`RecipientSuggestionsPanelController`); given less height than its rows
/// need (no room on the screen), the rows scroll and follow the selection.
struct RecipientSuggestionsView: View {
    /// The suggestions.
    let suggester: RecipientSuggester
    /// The card's height; `nil` for the height of its rows.
    var height: CGFloat?
    /// Accepts the suggestion at a position.
    let onPick: (Int) -> Void

    /// The popover's width.
    static var width: CGFloat { Metrics.scaled(320) }
    /// A row's height.
    static var rowHeight: CGFloat { Metrics.scaled(36) }
    /// The padding around the rows.
    static let padding: CGFloat = 6

    /// The card's height for a number of rows.
    ///
    /// - Parameter rows: The number of rows.
    /// - Returns: The rows and the padding around them.
    static func height(rows: Int) -> CGFloat {
        CGFloat(rows) * rowHeight + 2 * padding
    }

    /// The suggestions shown (six at most).
    private var people: [Person] {
        Array(suggester.suggestions.prefix(Int(RecipientSuggester.limit)))
    }

    /// The card.
    var body: some View {
        content
            .frame(width: Self.width, height: height)
            .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
            .compositingGroup()
            .popoverShadow()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recipient suggestions")
    }

    /// The rows, scrolling when the card is shorter than they are.
    @ViewBuilder
    private var content: some View {
        if let height, height < Self.height(rows: people.count) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    rows.padding(.horizontal, Self.padding)
                }
                .padding(.vertical, Self.padding)
                .onChange(of: suggester.highlighted) { _, index in
                    proxy.scrollTo(index)
                }
                .onChange(of: suggester.suggestions) { _, _ in
                    // Other people may be in the same row, scrolled out of sight.
                    proxy.scrollTo(suggester.highlighted)
                }
            }
        } else {
            rows.padding(Self.padding)
        }
    }

    /// One row per person.
    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(people.enumerated()), id: \.offset) { index, person in
                SearchHintRowView(
                    row: Self.row(for: person), isSelected: index == suggester.highlighted
                ) {
                    onPick(index)
                }
                .id(index)
            }
        }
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
