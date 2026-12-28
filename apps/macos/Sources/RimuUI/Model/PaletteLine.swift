/// One line of the command palette's list.
enum PaletteLine: Identifiable {
    /// The header over the results of a section that follow each other; the
    /// place of the first one tells it from the section's other headers.
    case header(PaletteSection, first: Int)
    /// A result and its position in the results.
    case result(PaletteEntry, index: Int)

    /// Stable id.
    var id: String {
        switch self {
        case .header(let section, let first): return "header.\(section.rawValue).\(first)"
        case .result(let entry, _): return Self.id(of: entry)
        }
    }

    /// The id of a result's line.
    ///
    /// - Parameter entry: The result.
    /// - Returns: The id.
    static func id(of entry: PaletteEntry) -> String {
        "result.\(entry.id)"
    }

    /// The lines for some results: each one, and a header wherever the section changes.
    ///
    /// - Parameter results: The results, in order.
    /// - Returns: The lines, in order.
    static func lines(of results: [PaletteEntry]) -> [PaletteLine] {
        results.enumerated().flatMap { index, entry -> [PaletteLine] in
            let result: PaletteLine = .result(entry, index: index)
            return index == 0 || results[index - 1].section != entry.section
                ? [.header(entry.section, first: index), result] : [result]
        }
    }
}
