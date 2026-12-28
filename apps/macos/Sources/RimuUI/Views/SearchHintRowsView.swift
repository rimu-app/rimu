import SwiftUI

/// The height of the main window's content, for a card that opens over it
/// and must not reach past its lower edge.
private struct MainWindowHeightKey: EnvironmentKey {
    /// No limit, until the window was laid out.
    static let defaultValue: CGFloat = .infinity
}

extension EnvironmentValues {
    /// The height of the main window's content.
    var mainWindowHeight: CGFloat {
        get { self[MainWindowHeightKey.self] }
        set { self[MainWindowHeightKey.self] = newValue }
    }
}

/// The rows of the search hint panel. When the window is too low for all of
/// them they scroll, and the selected row is kept in view.
struct SearchHintRowsView: View {
    /// The main window model.
    let model: AppModel
    /// The rows.
    let rows: [SearchHintRow]
    /// The most height they may take.
    let maxHeight: CGFloat

    /// All rows, or as many as fit with the others a scroll away.
    var body: some View {
        if Self.height(of: rows) <= maxHeight {
            stack
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    stack
                }
                .frame(height: maxHeight)
                .onChange(of: model.searchHints.selected) { _, _ in
                    showSelected(with: proxy)
                }
                .onChange(of: rows) { _, _ in
                    // Another row may be in the same place, scrolled out of sight.
                    showSelected(with: proxy)
                }
            }
        }
    }

    /// Scroll to the selected row.
    ///
    /// - Parameter proxy: The list's scroll proxy.
    private func showSelected(with proxy: ScrollViewProxy) {
        let selected: Int = model.searchHints.selected
        if rows.indices.contains(selected) {
            proxy.scrollTo(rows[selected].id)
        }
    }

    /// The rows under each other.
    private var stack: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                SearchHintRowView(row: row, isSelected: model.searchHints.selected == index) {
                    model.chooseSearchHint(index)
                }
            }
        }
    }

    /// The height of rows under each other: 36 for a person, 32 for the others.
    ///
    /// - Parameter rows: The rows.
    /// - Returns: The height at the current text size.
    static func height(of rows: [SearchHintRow]) -> CGFloat {
        rows.reduce(0) { $0 + Metrics.scaled($1.person == nil ? 32 : 36) }
    }
}
