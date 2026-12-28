import SwiftUI

/// One result: icon, label, the reason when unavailable, the keycap. A click
/// runs it and the pointer highlights it. Compared by what it shows, so that
/// moving the highlight draws two rows again and not the whole list.
struct PaletteResultRow: View, Equatable {
    /// The main window model.
    let model: AppModel
    /// The entry.
    let entry: PaletteEntry
    /// Its position in the results.
    let index: Int
    /// Whether it is the highlighted one.
    let isSelected: Bool

    /// Whether two rows show the same and act on the same entry. The model
    /// is left out: a window has one for as long as it lives.
    ///
    /// - Parameters:
    ///   - lhs: A row.
    ///   - rhs: Another.
    /// - Returns: `true` when nothing has to be drawn again.
    nonisolated static func == (lhs: PaletteResultRow, rhs: PaletteResultRow) -> Bool {
        lhs.isSelected == rhs.isSelected && lhs.index == rhs.index && lhs.entry == rhs.entry
    }

    /// The row.
    var body: some View {
        Button {
            model.startPaletteEntry(entry)
        } label: {
            PaletteRowView(
                icon: entry.icon,
                title: entry.title,
                detail: entry.disabledReason,
                key: entry.shortcut.map { $0.count == 1 ? $0.lowercased() : $0 },
                state: isSelected ? .selected : .normal
            )
            .opacity(entry.disabledReason == nil ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { model.palette.highlight(index) }
        }
        .help(entry.disabledReason ?? entry.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
