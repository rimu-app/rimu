import RimuCore
import SwiftUI

/// A compact recipients line ("to Anna, Bob +3"): names, a person's details
/// on hover (`ContactDetailsPanel`), the full list on click. Without room for all of it the names are cut, not
/// the label or the count.
struct PeopleLine: View {
    /// How many people show before "+N".
    static let collapsedLimit: Int = 3

    /// "to" or "cc".
    let label: String
    /// The people.
    let people: [Person]
    /// Whether the full list is shown.
    @State private var expanded: Bool = false

    /// The label, then each person, then a "+N" toggle when there are more.
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label)
                .foregroundStyle(Palette.textTertiary)
                .fixedSize()
            ForEach(Array(visible.enumerated()), id: \.offset) { index, person in
                Text(Self.name(of: person) + (index < visible.count - 1 ? "," : ""))
                    .foregroundStyle(Palette.textSecondary)
                    .contactDetails(of: person, tooltip: person.email.isEmpty ? Self.name(of: person) : person.email)
                    .textSelection(.enabled)
            }
            if people.count > Self.collapsedLimit {
                Button(expanded ? "less" : "+\(people.count - Self.collapsedLimit)") {
                    expanded.toggle()
                }
                .buttonStyle(.link)
                .foregroundStyle(Palette.accent)
                .fixedSize()
                .help(expanded ? "Show fewer" : people.map(\.email).joined(separator: ", "))
            }
        }
        .font(Typography.caption)
        .lineLimit(expanded ? nil : 1)
    }

    /// The people shown: all when expanded, else the first few.
    private var visible: [Person] {
        expanded ? people : Array(people.prefix(Self.collapsedLimit))
    }

    /// The name shown for a person: display name, else address.
    ///
    /// - Parameter person: The person.
    /// - Returns: The text.
    static func name(of person: Person) -> String {
        if let name = person.name, !name.isEmpty {
            return name
        }
        return person.email.isEmpty ? "(unknown)" : person.email
    }
}
