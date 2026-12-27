import SwiftUI

/// The folder of a search result (Figma "66 · Folder on search results"):
/// its icon, 4, and as much of its names as fits, both in the faint colour
/// of the time above it. The tooltip says everything.
struct ResultFolderView: View {
    /// The folder.
    let folder: ResultFolder
    /// The colour of the icon and the text.
    let color: Color

    /// The icon and the first text that fits; the last is cut at the end.
    var body: some View {
        HStack(spacing: Metrics.scaled(4)) {
            IconView(folder.icon, size: Metrics.scaled(12), color: color)
            ViewThatFits(in: .horizontal) {
                ForEach(folder.texts, id: \.self) { text in
                    Text(text)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(color)
        }
        .frame(height: Metrics.scaled(14))
        .contentShape(Rectangle())
        .rowTooltip(folder.title)
    }
}
