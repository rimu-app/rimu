import SwiftUI

/// The command palette's ranked results under their section headers (padding
/// 6/8/8/8), at most 320 pt high. Only the rows in sight are built, however
/// many folders there are to go to, and a move of the highlight draws two of them again.
struct PaletteResultsView: View {
    /// The main window model.
    let model: AppModel

    /// The headers and rows. New results start at their top, in a scroll view
    /// of their own: a lazy stack only guesses where its lines are while they
    /// change. The list scrolls to a row the keys highlight. It
    /// stays where it is when the pointer highlights one: rows also pass
    /// under a resting pointer while the wheel turns.
    var body: some View {
        let list: [PaletteEntry] = model.palette.results
        let lines: [PaletteLine] = PaletteLine.lines(of: list)
        let highlighted: Int = model.palette.highlighted
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if list.isEmpty {
                        Text("No command or mailbox matches")
                            .font(Typography.body)
                            .foregroundStyle(Palette.textTertiary)
                            .padding(12)
                            .frame(maxWidth: .infinity)
                    }
                    // One view for each line: a lazy stack finds a line out of sight by its place only then.
                    ForEach(lines) { line in
                        switch line {
                        case .header(let section, _):
                            header(section)
                        case .result(let entry, let index):
                            PaletteResultRow(model: model, entry: entry, index: index, isSelected: index == highlighted)
                                .equatable()
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .id(model.palette.listings)
            .frame(maxHeight: Metrics.scaled(320))
            .keepsChosenRowInView(reveals: model.palette.reveals) {
                if let entry = model.palette.selected {
                    proxy.scrollTo(PaletteLine.id(of: entry))
                }
            }
        }
    }

    /// A section's header.
    ///
    /// - Parameter section: The section.
    /// - Returns: The header.
    private func header(_ section: PaletteSection) -> some View {
        Text(section.rawValue)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .padding(.leading, 12)
    }
}
