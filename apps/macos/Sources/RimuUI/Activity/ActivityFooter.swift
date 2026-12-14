import RimuCore
import SwiftUI

/// The footer (Figma "Footer"): a 1 pt border/subtle line on top, padding
/// 8/20/10/20; "1,204,388 messages · 6.2 GB on this Mac" (Caption,
/// text/tertiary) on the left, "Export log…" (Caption Medium, text/accent)
/// on the right.
struct ActivityFooter: View {
    /// The store's statistics, once read.
    let storage: StorageStats?
    /// Saves the log as a file.
    let onExport: () -> Void

    /// The footer.
    var body: some View {
        HStack(spacing: 8) {
            Text(storage.map { ActivityFormat.storageLine($0) } ?? "")
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onExport) {
                Text("Export log…")
                    .font(Typography.captionMedium)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textAccent)
            }
            .buttonStyle(.plain)
        }
        .frame(height: Metrics.scaled(14))
        .padding(.top, 8)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }
}
